# TILES Belt

The projector's picture for an L-shaped surface: a Processing sketch (`TilesBelt/`) driven by
Show Control over the network. Show Control's Screens → Projector sets everything (look,
colours, motion, the warp onto the surface); the sketch also takes keys (H lists them).

## How it finds Show Control

Every 2 s the sketch broadcasts `SCOSC <port> {state}` to UDP 4217. Show Control sends the show's
OSC (`/sc/...`: kicks, snares, hats, BPM, colours, blackout, flash) to every sketch it hears, and
its Projector screen sends `/tb/...` commands to the one it's showing. Nothing to set up; the
laptop only needs to be on the same network.

## More than one projector

Each computer running the sketch shows up by itself. On one computer, run a second copy for the
second projector: it takes the next free port (7000, 7001, ...), adds its number to its name and
keeps its own settings, warp included. The autopilot runs them all together; Screens → Projector
has a chip for each, to warp them one by one.

Any other projection that broadcasts the same message without TILES Belt's looks (the eyes) gets
its own card and its own lane on the Live page. It receives the show's OSC, and the autopilot
leaves its look alone.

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
projector's output to 1280×720 helps most.

## Notes

- Shapes are drawn as polygons straight to the screen: off-screen buffers fail on some Macs.
- The warp (six corner pins) is a perspective for each arm, split on the corner's diagonal, applied
  to every shape's corners; a lens fix bends it back, keeping the corners on their pins.
- Settings are kept in `TilesBelt/data/settings.json`, a second copy's in `settings-7001.json` and so
  on (not in git).
