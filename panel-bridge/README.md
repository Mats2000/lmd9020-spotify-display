# Panel bridge

An ESP32-C3 SuperMini beside the LED panel (the CoolLEDUX, 96 x 16). It holds the panel's
Bluetooth link close and fast (it asks for the panel's fastest timing, which macOS never lets an
app do) and takes everything from Show Control over Wi-Fi. When Show Control goes quiet, it keeps
the panel going on its own, and switches it off after 30 minutes without Show Control.

## Flashing it (once, over USB)

1. `include/secrets.h` holds `WIFI_SSID` and `WIFI_PASSWORD` (git-ignored; copied from the
   display's own secrets.h). The board joins 2.4 GHz Wi-Fi only.
2. Plug the SuperMini into the Mac. If no new serial port shows up, hold its BOOT button while
   plugging it in.
3. From this folder: `pio run -t upload`, then `pio device monitor` to watch it (it also sends
   its log lines to Show Control's display.log, marked [panel]).
4. Close the CoolLED app on the phone: the panel takes one Bluetooth connection at a time.
   Show Control lets go of its own link as soon as it hears the bridge.

## What goes between them

The bridge says `PANEL1 <width> <height> <linked>` by broadcast on UDP 4216 every 2 s. Show
Control sends it `PNL` + a letter + bytes on UDP 4215:

| Letter | Bytes | Meaning |
|---|---|---|
| S | start (12) + packed program | a live picture (the newest wins) |
| M | 1 or 0 | live (play what's sent) or rest (play the timeline); every 2 s while live |
| B | v | brightness 0-255 |
| O | 1 or 0 | the panel on or off |
| C | | a new timeline coming: forget the old |
| F | number (2) + start (12) + packed | one of the timeline's pictures |
| T | count (2) + stretches of 13 bytes | start ms (4), length ms (4), first picture (2), frames (1), ms a frame (2) |
| G | | the timeline starts now (the bridge answers `PNLK` + pictures (2) + stretches (2)) |

A picture is the panel's own program (see tools/showcontrol/panel/README.md): its start packet
(02, CRC-32, length, 00 01 01) and the program LZSS-packed. The bridge adds the framing, cuts
the data into 420-byte pieces, keeps every frame inside one Bluetooth write, sends the next only
once the panel answers the last piece (or 0.4 s), takes 40 ms between, and slows down when the
panel misses frames.

Live: while Show Control runs it streams what the panel shows and says live every 2 s. Rest:
when it quits, the Mac sleeps, or nothing comes for 10 s, the bridge plays the resting timeline
Show Control sends every 5 minutes: the next 36 minutes of resting pages, drawn ahead (each
minute's clock, the meal for its hour, the weather, the moon, a loop), about 35-50 KB of the
140 KB it keeps. After 30 minutes with nothing from Show Control, the panel goes off; it comes
back on the moment Show Control is heard again.
