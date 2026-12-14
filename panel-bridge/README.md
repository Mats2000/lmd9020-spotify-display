# Panel bridge

An ESP32-C3 SuperMini beside the LED panel (the CoolLEDUX, 96 x 16). It holds the panel's
Bluetooth link close and fast (it asks for the panel's fastest timing, which macOS never lets an
app do) and takes everything from Show Control over Wi-Fi. Without Show Control it runs the panel
by itself, for as long as it has power.

## On its own

Give the board its own USB charger, not the Mac's port. From power alone it finds the panel,
switches it on and plays the show built into its firmware:

- The day, for 40 s between every few pages: today down the sign from midnight to midnight, a
  quarter of an hour a row. The sky by the sun's height, rain falling in the hours it's likelier
  than not, events as blocks, a bright line for now, and what's behind it dark.
- The time, the meal for its hour, the date, the sky, high and low, rain, the next sunrise or
  sunset, the moon, air and UV (10 s each, the meal 15), then a loop for a minute, all 14 by turns,
  in the Sentia colours.
- Rain on its way (within two hours, from the 15-minute forecast) and the next event (within 16
  hours: its time, how long till it starts, then its name running up the panel). Rain, and an event
  less than an hour off, come round twice a cycle.
- The events are from the Mac's calendar: Show Control sends today's and the next two days' (8
  at most) every 5 minutes.
  They're kept in memory only, so after a replug there are none until Show Control runs again.
- The time comes from the network, the weather from Open-Meteo every 15 minutes. With no Wi-Fi it
  plays the loops, plus the clock and the pages that need no weather if it has had the time since
  it was plugged in.
- 90% brightness by day, 70% by night, following Atlanta's sun (`DAY` and `NIGHT` in
  main.cpp).
- Show Control takes over the moment it's heard, and the board carries on when it goes quiet. A
  Blackout holds until Show Control lifts it or the board is replugged.
- Left alone, it asks for Wi-Fi again each minute it's down, links again to a panel that stops
  answering, and starts over after 10 minutes without the panel.

The pictures are drawn by Show Control's own code into `rest/rest.bin`. Run `rest/make.sh` after
changing a loop or a page there (it also tests `src/rest.h`, which plays them), then flash.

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
| M | 1 or 0 | live (play what's sent) or rest (play its own show); every 2 s while live |
| B | v | brightness 0-255 |
| O | 1 or 0 | the panel on or off |
| E | number (1) + how many (1) + start, seconds since 1970 (4) + minutes (2) + width (2) + packed greys | a coming event and its title's picture; 0 of 0: none |

A picture is the panel's own program (see tools/showcontrol/panel/README.md): its start packet
(02, CRC-32, length, 00 01 01) and the program LZSS-packed. The bridge adds the framing, cuts
the data into 420-byte pieces, keeps every frame inside one Bluetooth write, sends the next only
once the panel answers the last piece (or 0.4 s), takes 40 ms between, and slows down when the
panel misses frames.

Live: while Show Control runs it streams what the panel shows and says live every 2 s. Rest: when
it quits, the Mac sleeps, or nothing comes for 10 s, the bridge plays its own show. That one is
always the right way up for the panel standing with its first column at the top, in the Sentia
colours: Turn round, own colours and the countdown are Show Control's only.
