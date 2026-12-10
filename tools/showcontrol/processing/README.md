# TILES Belt

The projector's picture for an L-shaped surface: a Processing sketch (`TilesBelt/`) driven by
Show Control over the network. Show Control's Screens → Projector sets everything (look,
colours, motion, the warp onto the surface); the sketch also takes keys (H lists them).

## How it finds Show Control

Every 2 s the sketch broadcasts `SCOSC 7000 {state}` to UDP 4217. Show Control sends the show's
OSC (`/sc/...`: kicks, snares, hats, BPM, colours, blackout, flash) to every sketch it hears, and
its Projector screen sends `/tb/...` commands to the one it's showing. Nothing to set up; the
laptop only needs to be on the same network.

## Running it

- On a Mac: open `TilesBelt/TilesBelt.pde` in Processing 4 and press Run.
- On Linux: build with Processing's command line (from this folder; Processing 4.3 on a Mac):

  ```
  J=/Applications/Processing.app/Contents/Java
  "$J/../PlugIns/jdk-17.0.8+7/Contents/Home/bin/java" -cp "$J/*:$J/core/library/*:$J/modes/java/mode/*" \
    processing.mode.java.Commander --sketch="$PWD/TilesBelt" --output="$PWD/export/linux-amd64" \
    --force --variant=linux-amd64 --no-java --export
  ```

  (`linux-aarch64` for a Raspberry Pi.) Copy the folder over, install Java 17
  (`sudo apt install openjdk-17-jre`) and run `./TilesBelt`.

## On a slow computer

Low power (Q, or the Projector screen) draws at 30 fps without edge smoothing. Setting the
projector's output to 1280×720 helps most. Trip is the heaviest look (a shader over every pixel).

## Notes

- Shapes are drawn as polygons straight to the screen: off-screen buffers fail on some Macs.
- The warp (four pins) is a perspective applied to every shape's corners, and undone per pixel in
  `trip.glsl`; the L must lie on one flat surface.
- Settings are kept in `TilesBelt/data/settings.json` (not in git).
