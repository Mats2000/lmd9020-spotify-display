// Show Control's Matter side: joins Matter lights as an extra controller (next to Alexa or Apple
// Home), then drives them for the app.
//   node lights.js pair <11-digit code> [name]   the code from the other app's "share" / "add another"
//   node lights.js list
//   node lights.js serve                         takes {"id","r","g","b","level","fade","kick"} on UDP 127.0.0.1:4005
//                                                ({"save"} before a show, {"restore"} after, {"release"}/{"take"});
//                                                no "id": every light. Prints "Released: <id>" when someone else
//                                                (Alexa) takes a light, and leaves it alone until {"take"}.
//   node lights.js forget <name>
// Matter's storage (the fabric and its keys) lives in matter.js's default place, not in the repo.
import { ServerNode } from "@matter/main";
import { ColorControlClient } from "@matter/main/behaviors/color-control";
import { LevelControlClient } from "@matter/main/behaviors/level-control";
import { OnOffClient } from "@matter/main/behaviors/on-off";
import { execFileSync } from "node:child_process";
import dgram from "node:dgram";

const controller = await ServerNode.create(ServerNode.RootEndpoint, { id: "show-control" });
const [command, ...args] = process.argv.slice(2);

const lights = () => [...controller.peers].filter(p => p.id !== undefined);

// The first endpoint with a colour or level control: the light itself.
function lightPart(peer) {
    for (const part of peer.parts) {
        if (part.stateOf(ColorControlClient) !== undefined || part.stateOf(LevelControlClient) !== undefined) return part;
    }
    return peer.parts.get(1);
}

function rgbToHueSat(r, g, b) {
    const mx = Math.max(r, g, b), mn = Math.min(r, g, b), c = mx - mn;
    let h = 0;
    if (c > 0) h = mx === r ? ((g - b) / c) % 6 : mx === g ? (b - r) / c + 2 : (r - g) / c + 4;
    h = (h * 60 + 360) % 360;
    return { hue: Math.round((h / 360) * 254), saturation: Math.round((mx ? c / mx : 0) * 254) };
}

switch (command) {
    case "pair": {
        const [pairingCode, name = `light-${Date.now() % 100000}`] = args;
        if (!pairingCode) throw new Error("Usage: node lights.js pair <code> [name]");
        await controller.peers.commission({ id: name, pairingCode: pairingCode.replace(/\D/g, "") });
        console.log(`Paired ${name}`);
        break;
    }
    case "list":
        for (const peer of lights()) console.log(peer.id);
        break;
    case "forget": {
        const peer = controller.peers.get(args[0]);
        if (!peer) throw new Error(`No light called ${args[0]}`);
        await peer.start();
        await peer.decommission();
        console.log(`Forgot ${args[0]}`);
        break;
    }
    case "serve": {
        await controller.start();
        // A Wi-Fi bulb dozing between messages misses the Mac's first look for it on the network, and
        // matter.js then waits two minutes to try again: each light is pinged at its last address
        // until it answers (the look-up is done then), up to ~3 s.
        const wake = peer => {
            for (const a of peer.state.commissioning?.addresses ?? []) {
                if (!a.ip?.includes(":")) continue;
                const [ip, iface] = a.ip.split("%");
                for (let i = 0; i < 6; i++) {
                    try {
                        execFileSync("ping6", ["-c", "1", ...(iface ? ["-I", iface] : []), ip], { stdio: "ignore", timeout: 600 });
                        break;
                    } catch {}
                }
            }
        };
        const all = new Map();  // id -> one light's part and show state
        for (const peer of lights()) {
            wake(peer);
            await peer.start();
            const light = { part: lightPart(peer), busy: false, next: null, saved: null, driving: false, released: false, trip: 0 };
            all.set(peer.id, light);
            // Each time the light reports it went off: one of the show's own offs (sent in the last
            // 1.5 s, not yet matched to a report) or someone else's. Someone else's (Alexa's) lets it
            // go, and it's left off, as asked, even if a kick was on its way.
            const changed = light.part.eventsOf?.("onOff")?.onOff$Changed;
            if (changed) {
                light.watched = true;
                changed.on(on => {
                    if (on !== false || !light.driving || light.released) return;
                    const now = Date.now();
                    if (now - (light.drivenAt ?? 0) < 5000) return;  // the light settling as the show takes it (a restart puts it back first)
                    light.ownOffs = (light.ownOffs ?? []).filter(t => now - t < 1500);
                    if (light.ownOffs.length) { light.ownOffs.shift(); return; }
                    if (!light.seenOn) return;
                    release(peer.id, light, "off");
                    setTimeout(() => light.part.commandsOf(OnOffClient).off().catch(() => {}), 400);
                });
            }
            console.log(`Ready: ${peer.id}`);
        }
        const targets = cmd => cmd.id ? [all.get(cmd.id)].filter(Boolean) : [...all.values()];

        // Colours and levels go one at a time per light, so they can't pile up in the bulb: while one
        // is under way only the latest waits. Kicks (below) skip the line.
        const timed = async (light, run) => {
            const t = Date.now();
            await run();
            const ms = Date.now() - t;
            light.trip = light.trip ? light.trip + (ms - light.trip) * 0.2 : ms;
        };
        const apply = async (light, cmd) => {
            light.busy = true;
            const part = light.part, fade = Math.round((cmd.fade ?? 0.3) * 10);  // tenths of a second
            try {
                if (cmd.off && part.stateOf(OnOffClient) !== undefined) {  // the show's blackout
                    light.ourOff = true;
                    light.offAt = Date.now();
                    (light.ownOffs ??= []).push(Date.now());
                    await timed(light, () => part.commandsOf(OnOffClient).offWithEffect({ effectIdentifier: 0, effectVariant: 1 }));
                }
                if (cmd.level !== undefined && part.stateOf(LevelControlClient) !== undefined) {
                    const level = Math.max(1, Math.min(254, Math.round(cmd.level * 254)));
                    light.ourOff = false;
                    await timed(light, () => part.commandsOf(LevelControlClient).moveToLevelWithOnOff({
                        level, transitionTime: fade, optionsMask: {}, optionsOverride: {},
                    }));
                }
                const cc = part.stateOf(ColorControlClient);
                if (cmd.kelvin !== undefined && cc?.colorTempPhysicalMinMireds !== undefined) {  // a white of its own (house lights)
                    const mireds = Math.max(cc.colorTempPhysicalMinMireds, Math.min(cc.colorTempPhysicalMaxMireds ?? 500, Math.round(1e6 / cmd.kelvin)));
                    await timed(light, () => part.commandsOf(ColorControlClient).moveToColorTemperature({
                        colorTemperatureMireds: mireds, transitionTime: fade, optionsMask: { executeIfOff: true }, optionsOverride: { executeIfOff: true },
                    }));
                } else if (cmd.r !== undefined && cc !== undefined) {
                    const hs = rgbToHueSat(cmd.r, cmd.g, cmd.b);
                    // Taken while off too (the show turns it off between strobe kicks).
                    await timed(light, () => part.commandsOf(ColorControlClient).moveToHueAndSaturation({
                        ...hs, transitionTime: fade, optionsMask: { executeIfOff: true }, optionsOverride: { executeIfOff: true },
                    }));
                }
            } catch (e) {
                console.error(`${e}`);
            }
            light.busy = false;
            const n = light.next;  // only the latest waiting command: late ones are stale
            light.next = null;
            if (n && light.driving) apply(light, n);
        };
        const queue = (light, cmd) => {
            if (!light.busy) return apply(light, cmd);
            light.next = cmd;
        };
        // A kick never waits: straight up (no fade), then down to `then` as soon as the bulb has it,
        // so the flash lasts one round trip. A newer kick takes over the fall. With "off", the fall is
        // an off with no fade instead (On/Off "off with effect": delayed all off, variant 1), for bulbs
        // that dim slowly whatever transition they're given. A swell (a bass note) has a `rise`: up
        // over that long, held there that long, then the fall.
        const kick = async (light, cmd) => {
            const part = light.part;
            if (part.stateOf(LevelControlClient) === undefined) return;
            const gen = light.kicks = (light.kicks ?? 0) + 1;
            const level = v => Math.max(1, Math.min(254, Math.round(v * 254)));
            const opts = { optionsMask: {}, optionsOverride: {} };
            try {
                light.ourOff = false;
                const rise = Math.round((cmd.rise ?? 0) * 10);
                await timed(light, () => part.commandsOf(LevelControlClient).moveToLevelWithOnOff({ level: level(cmd.level), transitionTime: rise, ...opts }));
                if (rise) await new Promise(r => setTimeout(r, rise * 100));
                if (cmd.then === undefined || gen !== light.kicks || !light.driving) return;
                if (cmd.off && part.stateOf(OnOffClient) !== undefined) {
                    light.ourOff = true;
                    light.offAt = Date.now();
                    (light.ownOffs ??= []).push(Date.now());
                    await part.commandsOf(OnOffClient).offWithEffect({ effectIdentifier: 0, effectVariant: 1 });
                    return;
                }
                await part.commandsOf(LevelControlClient).moveToLevelWithOnOff({
                    level: level(cmd.then), transitionTime: Math.round((cmd.fall ?? 0.15) * 10), ...opts,
                });
            } catch (e) {
                console.error(`${e}`);
            }
        };
        setInterval(() => {
            for (const [id, light] of all) if (light.trip) console.log(`Lag: ${id} ${Math.round(light.trip)}`);
        }, 5000);

        // Each light as it was before the show, put back after it (and when the app quits).
        const save = light => {
            if (light.saved || light.released) return;
            const p = light.part;
            light.saved = {
                on: p.stateOf(OnOffClient)?.onOff, level: p.stateOf(LevelControlClient)?.currentLevel,
                colour: p.stateOf(ColorControlClient) && { ...p.stateOf(ColorControlClient) },
            };
            light.driving = true;
            light.drivenAt = Date.now();
            light.seenOn = false;
            light.seenHue = false;
        };
        const restore = async light => {
            light.driving = false;
            light.next = null;
            const s = light.saved;
            light.saved = null;
            if (!s || light.released) return;
            const part = light.part, opts = { transitionTime: 5, optionsMask: {}, optionsOverride: {} };
            try {
                const c = s.colour, cc = part.commandsOf(ColorControlClient);
                if (c?.colorMode === 2 && c.colorTemperatureMireds) await cc.moveToColorTemperature({ colorTemperatureMireds: c.colorTemperatureMireds, ...opts });
                else if (c?.colorMode === 1 && c.currentX !== undefined) await cc.moveToColor({ colorX: c.currentX, colorY: c.currentY, ...opts });
                else if (c?.currentHue !== undefined) await cc.moveToHueAndSaturation({ hue: c.currentHue, saturation: c.currentSaturation, ...opts });
                if (s.level) await part.commandsOf(LevelControlClient).moveToLevelWithOnOff({ level: s.level, ...opts });
                if (s.on === false) await part.commandsOf(OnOffClient).off();
            } catch (e) {
                console.error(`${e}`);
            }
        };
        const release = (id, light, why) => {
            if (light.released) return;
            light.released = true;
            light.driving = false;
            light.saved = null;  // the light is someone else's now: nothing to put back
            light.next = null;
            console.log(`Released: ${id} ${why}`);
        };

        // Someone else (Alexa, a routine, the switch) turned a light off mid-show: let it go until the
        // app takes it back. (Colour reports aren't used: a bulb lights pale colours with its white
        // LEDs and reports "white", and the hue it reports drifts from the one sent.)
        setInterval(() => {
            for (const [id, light] of all) {
                if (!light.driving || light.released) continue;
                const p = light.part, on = p.stateOf(OnOffClient)?.onOff, c = p.stateOf(ColorControlClient);
                if (on === true) light.seenOn = true;
                // Off, on two checks running and not just after the show's own off (the bulb reports it a
                // few hundred ms late, often after the next kick has turned it back on).
                const offNow = !light.watched && light.seenOn && on === false && !light.ourOff && Date.now() - (light.offAt ?? 0) > 3000;
                light.offSeen = offNow ? (light.offSeen ?? 0) + 1 : 0;
                if (light.offSeen >= 2) { release(id, light, "off"); continue; }

            }
        }, 500);

        for (const signal of ["SIGTERM", "SIGINT"]) process.on(signal, async () => {
            await Promise.race([Promise.all([...all.values()].map(restore)), new Promise(r => setTimeout(r, 3000))]);
            process.exit(0);
        });

        const sock = dgram.createSocket("udp4");
        sock.on("message", data => {
            let cmd;
            try { cmd = JSON.parse(data.toString()); } catch { return; }
            for (const light of targets(cmd)) {
                const id = [...all].find(([, l]) => l === light)[0];
                if (cmd.save) save(light);
                else if (cmd.restore) restore(light);
                else if (cmd.release) release(id, light, "app");
                else if (cmd.take) {
                    if (light.released) console.log(`Taken: ${id}`);
                    light.released = false;
                } else if (!light.driving || light.released) continue;  // nothing drives a light outside its show
                else if (cmd.kick) kick(light, cmd);
                else queue(light, cmd);
            }
        });
        sock.bind(4005, "127.0.0.1");
        console.log("Listening on 127.0.0.1:4005");
        break;
    }
    default:
        console.log("Commands: pair <code> [name], list, serve, forget <name>");
}
if (command !== "serve") process.exit(0);
