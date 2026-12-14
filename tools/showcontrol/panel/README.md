# The LED panel

A flexible 27" x 5" P6 RGB panel sold with the CoolLED1248 phone app, stood on its end
beside the LMD-9020. Show Control drives it over Bluetooth LE (Panel.swift); it's the
middle tab on the Screens page.

## The panel we have: CoolLEDUX, 96 x 16, 12-bit colour

It advertises as `CoolLEDUX`; its maker data (after the 2-byte company ID `e2 00`) reads
16 rows, 96 columns, colour mode 3 (UX). The UX panels share the framing below but not the
commands, decoded from the CoolLED1248 app by [CoolLedDiy](https://github.com/oe7set/CoolLedDiy)
(no licence, so read for the protocol only, none of its code taken):

- `04 v` brightness (0-255), `05 0/1` on/off; no hello, mode or speed commands (`0C` mirrors).
- Everything drawn goes as one program: a start `02` + CRC-32 (4) + program length (4) +
  `00 01 01`, answered; the program LZSS-packed (sent here as all literals) in 1024-byte
  pieces `03 00` + packed length (4) + piece (2) + size (2) + data + XOR of all but the `03`,
  180-byte writes 15 ms apart; 0.1 s; then `1A 00` to play.
- The program: 8 zeros, `01 00`, one block: size (4, block length), type (`02` still, `03`
  loop), 7 zeros, layer, start column and row (2 each), width and height (2 each), then a still's
  mode, speed (0-255), stay, data length (4), or a loop's `00`, frame time in ms (2), data
  length (4); then the pixels.
- Pixels: 12-bit colour, two bytes each (`R`, `G<<4 | B`), column by column from the top.
- The CRC-32: polynomial `04C11DB7` from all ones, each byte 32 shifts with its bits fed in
  over the last eight, no reflection, no final XOR.

On the first try (2026-11-30) Show Control still spoke the CoolLEDX protocol and read the size
two bytes off (112 x 20): the panel answered power (`09 01`) and speed (`07 00`); each loop
piece began `04 00`, which a UX panel takes as brightness 0; the picture pieces got no answer.

What works on it, and how Show Control plays it (2026-11-30):

- Stills: right size, colours and orientation (the Bench's test picture).
- Its own loops (`03` blocks) don't run: one-bit frames freeze, 12-bit ones garble. So Show
  Control plays every loop itself, a still at a time: each frame's start, data and play in one
  run of writes, a frame never split across two writes (split, about one in twelve came out
  wrong: the data's answer ends `04`), data in 420-byte pieces, the next frame only after the
  panel answers the last one's data (or a quarter second), at most 14 a second, a frame the same
  as the one up not sent. About 8-9 frames a second; frames pack to 400-700 bytes (plasma and
  fire posterised to three shades between colours so they pack small).
- Too much at once crashed it (a burst of frames plus about 20 brightness changes a second: it
  went silent, dropped the link after 36 s and needed replugging). The kick's brightness now
  goes in steps of 12 or more, at most every 120 ms.
- Its answers: start `02 00` or `02 01` (meaning unknown), each data piece `03 00 00 00 00`
  (`… 04`: came wrong), brightness echoed `04 v`, on/off echoed.

Still to see on it: whether a picture wider than 96 scrolls (sent with its own width and mode
2), what the still's speed byte means, whether loops want colour or one-bit frames (the decoded
app sends one-bit; the Bench has a switch), and whether the start is always answered.

## How the CoolLEDX panels are driven

The protocol is CoolLEDX's, as decoded by the open-source
[coolledx driver](https://github.com/UpDryTwist/coolledx-driver) (MIT):

- Characteristic `FFF1` (write and notify), found under any service.
- A frame is `01`, then the length (2 bytes, big-endian) and the body with every `01`, `02`, `03`
  written as `02 05`, `02 06`, `02 07`, then `03`.
- Bodies: `08 b` brightness, `09 0/1` on/off, `07 s` speed, `06 m` mode (1 still, 2 left ... 7
  picture), `01 h0..h7 c0..c7` the panel's own music bars, `23 01` hello.
- A picture (`03`) or a loop of frames (`04`) goes in 128-byte pieces, each answered before the
  next: `cmd 00 total16 index16 size8 data xor8`. The payload starts with 24 zero bytes. A
  picture then has a 2-byte length; a loop has a frame count and a 2-byte speed (512).
  Pixels are three one-bit planes, red then green then blue; each runs column by column, 8 rows
  to a byte, top row the high bit. That gives seven colours and black.
- The panel's size and colour mode come from its advertisement (maker data: MAC, height,
  width, colour mode, firmware).

What changes how fast it can go:

- Small commands (brightness, speed, invert, bars) go without waiting for an answer, about
  20–50 ms each, so Flash lands at once and the bars run about 20 times a second.
- A picture is around a dozen pieces, each answered: a few tenths of a second.
- A 12-frame loop is about a hundred pieces: a few seconds, sent once per song. The panel then
  plays it by itself.

## What it shows

- **Neon:** a standing English sign (OPEN, NIGHT, HOTEL...) with a dotted glow, a letter
  flickering out, and rain.
- **Plasma, Rise:** old-console loops: dithered plasma, and motes rising through haze.
- **Elevator:** a lit car rides up its shaft, its display reading ML, P3 to P6, then 7 to 11. It
  pulls away slowly, slows into 11 and stops there, once per song. The panel can only loop, so
  once it has played the ride through, the last frame goes over as a still. When that is depends
  on our guess of the panel's pace, so it's for the first day to check.
- **Lightning:** a bolt crawls down and branches, the sky flashes, the bolt fades back into the
  clouds; a new bolt with each song.
- **Drip, Sweep, Tunnel, Fire, Helix, Warp, Ripple, Checker:** more loops on trial.
- **1113:** the number up the panel, drawn in by a scan line, then a band of colour runs through
  it, then a red and blue glitch, then it holds lit.
- **Colours:** the cover's colours in solid bands.
- **Bars:** a car stereo's display from about 2000, drawn by Show Control: segmented columns in
  the theme's colours with white tips, peaks that hang then drop, the unlit segments a dotted
  grid, the BPM on top. It goes over as pictures, the newest each time the last has landed, so
  on the panel it runs at whatever the link allows (a few frames a second, to be measured).
  The panel's own bars command (`01`) is still in LEDPanel.bars if that turns out too slow.
- **Text:** your words.

Live, with small commands only (the panel plays a loop's frames at its own pace; they can't be
steered one by one over Bluetooth):

- **Tempo:** a loop's speed is the Speed slider scaled by the tempo against 120 BPM.
- **Flash:** turns the panel inside out (`0C 01`) at full brightness. Whether its invert is a
  colour invert is for the first day to show.
- **Own colours:** with the autopilot off, the panel can wear colours picked for it instead of
  the show's (each becomes the nearest of its seven).
- **Shuffle:** a different loop with each song, and every 3 minutes while nothing plays.
- **Autopilot:** while it runs on the Live page it picks the panel's show too: a loop, the song,
  the colours or the bars, from a few that suit its display style (Show.panelShow). The panel
  and this Mac's screen wear the autopilot's colours (its palette, or its look's scheme), with
  lamps or without.

Anything longer than the panel (the song, a long text, a page of the weather lying down) runs
along it, and the window's preview runs it the same way. The preview and every loop in the
Loops row keep tempo and flash as the panel would, panel or no panel.

Every loop plays in the window's Loops row in the song's colours, panel or no panel; a click
puts it on the panel. Upright letters stack the text one letter above the next when the panel stands. Turn round
turns everything half a turn. The song itself stays on the LMD-9020; the panel never shows it. With nothing playing for 20 s
it rests on the day (today down the panel, midnight to midnight, a quarter of an hour a row: the
sky, rain in its hours, events as blocks, a line for now, what's past dark), and between, by turns:
the time and Atlanta's temperature; rain starting within two hours ("RAIN 40
MIN"); the next event within 16 hours, its time and how long till then, then its name; a meal that tilts back and forth (milk
pouring 5-11, ramen with steam 11-4, two martinis clinking after); the date; the sky; the high
and low; the chance of rain in the next 8 hours and when; the next sunrise or sunset; the moon
as it is tonight (worked out on the Mac); air quality and UV in green-to-red; your countdown (a date and a word, set on the tab). Each
10 s (a meal 15, a line as long as it takes to pass), then a loop for a minute. Rain on its way and an event within the hour come round twice.
The events are the Mac's Calendar's (asked once). The brightness
slider is the night's; by day the panel runs at 9/7 of it (70% and 90%), music or not. The
weather and air come from Open-Meteo, at most every 15 minutes.

## First day with it (not tried on the panel yet)

1. Close the CoolLED app on the phone: the panel takes one connection at a time.
2. Screens → LED panel → Find the panel, then pick it. macOS asks for Bluetooth once.
3. Bench → Test picture: seven colour bands plus a white bar at the first column. This shows
   the size, the colour order, and which end is the top (use Turn round if it's upside down).
4. Everything sent and every answer is in `~/Library/Logs/Show Control/panel.log`. Its name
   (`CoolLEDX`, `CoolLEDU`, `CoolLEDUX`...), its maker data and its replies are what to look at
   if something doesn't draw.
5. Bench → command bytes sends one body, framed for you (`08 ff` is full brightness).

What isn't known until it's here:

- The panel's real name and protocol variant. The driver only proves CoolLEDX; the
  CoolLED1248 panels may be a U/UX model.
- Whether the 20-row height (not a multiple of 8) is padded the way we pad it.
- Whether full-colour models want another pixel format.
- The units of a loop's speed.
- How many radio frames a second the link carries.

`scan.swift` here is the same look-around from Terminal:

    swiftc -O -o scan scan.swift -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist
    ./scan CoolLED
