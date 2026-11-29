// Show Control's side: it posts its state when it changed (and its sign-in check when that
// changes) and gets the taps waiting, holding on up to `wait` seconds for one when there are none.
// Idle, that's one Redis command. `flush` drops taps queued while the Mac wasn't listening.
import { redis, blpop, isMac, body } from "./_relay.js";

export default async function handler(req, res) {
    if (req.method !== "POST" || !isMac(req)) return res.status(401).end();
    const b = body(req);
    const p = redis.pipeline();
    if (b.state) p.set("sc:state", JSON.stringify(b.state), { ex: b.state.webOff ? 86400 : 300 });
    if (b.auth?.none) p.del("sc:auth");
    else if (b.auth) p.set("sc:auth", JSON.stringify(b.auth));
    if (b.flush) p.del("sc:taps");
    else p.lpop("sc:taps", 50);
    const out = await p.exec();
    let taps = (!b.flush && out[out.length - 1]) || [];
    const wait = Math.max(0, Math.min(25, Number(b.wait) || 0));
    if (!taps.length && wait > 0) {
        const got = await blpop("sc:taps", wait);
        if (got) taps = [got];
    }
    res.status(200).json({ taps: taps.map(t => (typeof t === "string" ? JSON.parse(t) : t)) });
}
