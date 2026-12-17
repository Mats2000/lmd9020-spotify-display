# Pris on the screens

Pris (a ChatGPT Dot) pops in on the LMD-9020 and the LED sign for a few seconds. She writes cues
into a private calendar; Show Control reads it and shows each cue once. Show Control holds no
inbox, repo or OpenAI credentials, listens to no microphone and opens no new endpoint.

## The art

`Pris-original-avatar.png` is the master and is never edited. `tools/make_pris.py` derives:

- `src/render/pris_avatar.h`: the whole unicorn for the LMD's card, 50 x 72 (narrowed for the
  display's wide pixels), on the card's colour, dithered to RGB332.
- `led-head.png`: the head with the neck's fold, 16 wide, for the sign.

`compare.png`: the master, the LMD's card as its firmware draws it, and the sign's frames.

## What each screen shows

- **LMD-9020**: a card at the foot of the screen (her, PRIS, the headline, the action on up to
  two lines) over whatever plays. Show Control sends one `LMDP` packet (three times; the same id
  again is ignored). The display draws the card itself and takes it down after the time it was
  given (at most 15 s), whether or not the Mac is still there. A card wakes a sleeping display
  for as long as it's up. Older firmware ignores the packet.
- **LED sign**: her head, then each word of the headline (or the `LED:` line) upright and still,
  a word too long to fit running up, then the `SCROLL:` line running up. It goes as still frames
  through the sign's usual path, then the sign goes back to its lane as it is by then. If the Mac
  goes away mid-cue, the sign's board takes over with its own show within 10 s.

## Where cues come from

1. **The calendar**: the one calendar on this Mac titled exactly `Pris Display`. None, or two of
   that name, and nothing is read (Settings says which). It's left out of the sign's day view
   and event pages. Read when the calendar changes and every minute.
   - Only timed, non-recurring events whose title starts `[PRIS]`.
   - Start and end are the window it may show in; the title after `[PRIS]` is the headline.
   - The description may hold `ACTION:`, `LED:` and `SCROLL:` lines, plain text.
   - Example: title `[PRIS] DEMO PREP`, description
     `ACTION: Check one keycap before printing the second set`, `LED: FIT CHECK`,
     `SCROLL: TEST ONE CAP`.
2. **A local fixture**: `~/Library/Application Support/Show Control/pris-fixture.json`, a list
   of `{"id", "headline", "action", "led", "scroll", "start", "end"}` (ISO 8601), for testing
   without Google.
3. **Show Control itself**: a screen not reachable for 3 minutes, or the sign missing pictures
   3 times in 5 minutes. Once per incident, shown only on the other screen.
4. **Test: PRIS ONLINE** on the Settings page.

What Pris writes into the calendar (build status from the TILES Build Checklist's `Wall-safe cue`
column, a verified paid order) is decided on her side; Show Control only shows what's there.

## What holds her back

Settings → Pris: off until switched on; Guests over; quiet hours (0:00 to 8:00 to start); at
least 2 minutes between cues; Dismiss. Blackout keeps her off both screens; a pinned look, Flash
or Strobe keeps her off that screen. A cue that can't show inside its window is let go, so
nothing piles up. Each cue shows once: its id is kept for a month, so a restart or reconnect
never replays it. The test cue skips off, quiet hours and the cooldown, not Blackout or guests.

## The log

`~/Library/Logs/Show Control/pris.log`: each cue's id and what became of it (up, shown, waiting
and why, expired, dismissed, how long the LMD took to answer), never its words. The LMD's own
lines (`pris <id> up`, `pris <id> gone`) are in `display.log`.

## Rolling back

- Show Control: switch Pris off in Settings. To remove it, check out the commit before Pris and
  run `./build.sh`.
- LMD-9020: `git checkout <commit before Pris> -- src lib && tools/ota.sh` (or leave it: with
  Pris off it's never sent a cue).
- The calendar: delete `Pris Display` in Google Calendar; Show Control then reads nothing.
