// TILES Belt: tiles on two conveyor belts shaped like an L, running into the corner and meeting
// on its diagonal, for a projector. Show Control (on any Mac on the network) sends its kicks,
// tempo, levels and colours by OSC: this sketch announces itself and Show Control finds it.
// H shows the keys; E edits the L's shape; Tab changes the look.

import java.net.*;

int oscPort = 7000;              // where Show Control's OSC comes in: the first free one from here, so
DatagramSocket oscIn;            // a second copy (another projector on this computer) has its own
final int ANNOUNCE_PORT = 4217;  // where Show Control listens for this sketch's announcement

final String[] LOOKS = {"Keys", "E", "1113", "Chevrons", "Pads", "Flip", "Rings", "Waves", "Shards", "Lightning", "Cubes", "Relief", "Scanner",
                         "Pop", "Snake", "Glitch", "Stars", "Sonar", "Tunnel", "Radar"};
final int FIELD = 7;  // from here on the looks use the whole L, not belts

// The four TILES keys, from TILES' footprint (shared/footprint/tiles-face.svg), as outlines in a
// 64-unit square.
float[][][] shapes = new float[4][][];

// The reference's twelve tiles: shape, background role, shape role. Each lane of a belt runs
// through them, two tiles along from the lane beside it.
final int[][] SEQ = {
  {0, 0, 1}, {1, 3, 5}, {2, 0, 2}, {3, 3, 2}, {0, 2, 6}, {1, 1, 0},
  {2, 3, 2}, {3, 0, 5}, {0, 7, 3}, {1, 3, 5}, {2, 2, 0}, {3, 4, 3},
};

// The Sentia E (its artwork's points, 1175 tall): the block, and each zigzag cut's top and bottom.
final float[] E_BLOCK = {258, 131, 1095, 1306};
final float[][] E_TOP = {{521, 486}, {601, 564}, {708, 471}, {817, 560}, {924, 469}, {1032, 557}, {1095, 494}};
final float[][] E_BOTTOM = {{475, 533}, {601, 637}, {708, 548}, {817, 637}, {924, 545}, {1032, 634}, {1095, 588}};

// Blocky 1 and 3, ten units tall (y down).
final float[][] ONE = {{1, 10}, {3, 10}, {3, 0}, {1.6, 0}, {0, 1.6}, {0, 2.6}, {1, 2}};
final float[][] THREE = {{0, 10}, {6, 10}, {6, 0}, {0, 0}, {0, 2}, {4, 2}, {4, 4}, {1.5, 4}, {1.5, 6}, {4, 6}, {4, 8}, {0, 8}};

// Roles: dark, deep, plum, hot, hot light, accent, pale, cool.
final String[] SCHEME_NAMES = {"Show Control", "Sentia", "Acid", "Ice", "Sunset", "Mono"};
final int[][] SCHEMES = {
  null,  // made from Show Control's three colours
  {#12051A, #6A3693, #8A1494, #FE2AFF, #FE75FF, #9B61FF, #DBBCFE, #565692},
  {#000000, #0B3D1F, #1F7A3A, #B6FF00, #E6FF80, #39FF88, #F2FFF0, #2A4A5A},
  {#00040C, #0A2A5E, #1450A0, #00C8FF, #80E8FF, #4F7DFF, #E6F6FF, #3A4A6A},
  {#0D0208, #5A1030, #A01A3A, #FF4A1C, #FF9A3C, #FF2A6A, #FFE2C0, #4A2A5A},
  {#000000, #202020, #404040, #FFFFFF, #D0D0D0, #909090, #F0F0F0, #606060},
};
float[][] pal = new float[8][3];  // what's on screen, easing to the chosen scheme

// The L, in window pixels: the outer corner, each arm's length, the arms' width; which way the
// arms run; tiles across an arm; tiles a beat; into the corner or out of it; shapes upright.
float cx, cy, vLen, hLen, T;
boolean flipX, flipY, reverse, upright = true, auto, full, low;  // low: for a slow machine
int across = 3, scheme = 0, look = 0, screen = 1;
float tilesPerBeat = 0.5;

// From Show Control, on the OSC thread.
volatile float bpm = 120, kickStrength = 0;
volatile int kicks = 0, snares = 0, hats = 0, oscAt = -100000;
volatile boolean blackout, flash, playing = true;
volatile int quietSince = 0;  // when Show Control last said the music stopped
float shown = 1;              // how much of the picture shows: down to black when the music's away
volatile int[] scColours = {#FF00FF, #6A00FF, #00E0FF};

float kickAmt = 1;  // how hard everything hits on the kick (Show Control: the scene's kick)
float pos = 0, pulse = 0, snarePulse = 0, beats = 0;
float nowS = 0;
HashMap<Long, float[]> presses = new HashMap<Long, float[]>();  // the pads look: tile → {when, role}
ArrayList<float[]> waves = new ArrayList<float[]>();  // the waves look: {beat born, strength, role}
float flashX, flashY;  // where the shards last lit up
int seenKicks = 0, seenSnares = 0, seenHats = 0, lastMs, demoBeat = -1, lastLook = 0, autoBeat = 0;
float wipe = 1;  // the change of look, sweeping out from the corner (0..1; 1 done)
boolean help, edit, warping;
// The warp onto the ceiling: where each of the L's six corners lands on it (null: flat). Each arm
// (0 the tall one, 1 the bottom one, split on the corner's diagonal) has a perspective of its own
// from its four corners' pins, so all six land exactly, every edge stays straight, and the tiles
// come out even however steep the projector's angle.
float[][] pins;
float[][] arm, armInv;   // L space to the screen, and back; null: flat
// The projector lens's bend, undone: around its centre (0-1 of the picture), k1 bending the middle
// and k2 more at the edges; the corners stay on their pins. grid: straight lines to tune it by.
float k1, k2, lensX = 0.5, lensY = 0.5;
boolean grid;
float[][] lensMiss;      // what the bend moves each pin by, given back so the corners stay put
final String[] PIN_NAMES = {"corner", "top", "top in", "inner", "end in", "end"};
int dragging = -1;
PFont font;

// The arm being drawn: its turn onto the screen, (d, a) → (x, y).
float m00, m01, m10, m11;

// OpenGL, or Java's own drawing: some Linux graphics drivers leave an OpenGL window white, so
// Linux draws without it unless settings say "gl": true.
boolean gl;

// The first copy keeps data/settings.json, the next ones a file each by their port.
String settingsFile() { return sketchPath(oscPort == 7000 ? "data/settings.json" : "data/settings-" + oscPort + ".json"); }

void settings() {
  for (int p = 7000; p < 7010 && oscIn == null; p++) {
    try {
      oscIn = new DatagramSocket(p);
      oscPort = p;
    } catch (Exception e) {
      println("Port " + p + " is taken, trying the next");
    }
  }
  // Full screen on the projector once set (F, then reopen).
  JSONObject j = new File(settingsFile()).exists() ? loadJSONObject(settingsFile()) : null;
  gl = j != null && j.hasKey("gl") ? j.getBoolean("gl") : platform != LINUX;
  String r = gl ? P2D : JAVA2D;
  if (j != null && j.getBoolean("full", false)) fullScreen(r, j.getInt("screen", 1));
  else size(1280, 720, r);
  if (j != null && j.getBoolean("low", false)) noSmooth(); else if (gl) smooth(4); else smooth();
}

void setup() {
  cx = width * 0.08; cy = height * 0.92; vLen = height * 0.84; hLen = width * 0.84; T = height * 0.24;
  load();
  frameRate(low ? 30 : 60);
  String[] names = {"triangle", "diamond", "square", "circle"};
  for (int i = 0; i < 4; i++) shapes[i] = outline(loadXML(names[i] + ".svg").getChild("path").getString("d"));
  String sora = System.getProperty("user.home") + "/Library/Fonts/Sora-Regular.ttf";
  font = new File(sora).exists() ? createFont(sora, 14) : createFont("SansSerif", 14);
  for (int i = 0; i < 8; i++) pal[i] = rgb(target(i));
  lastMs = millis();
  new OscIn().start();
  new Announce().start();
  noCursor();
}

void draw() {
  for (Object[] c; (c = remote.poll()) != null; ) command((String) c[0], (float[]) c[1]);
  int now = millis();
  float dt = min(0.1, (now - lastMs) / 1000.0);
  lastMs = now;

  // No Show Control for a few seconds: a kick on every beat at its last tempo, to see it move.
  boolean live = now - oscAt < 3000;
  if (!live) {
    int beat = floor(now / 60000.0 * bpm);
    if (beat != demoBeat) {
      demoBeat = beat;
      kickStrength = 0.8;
      kicks++;
      if (beat % 2 == 1) snares++;
      hats++;
    }
  }
  nowS = now / 1000.0;
  if (kicks != seenKicks) {
    seenKicks = kicks;
    pulse = max(pulse, kickStrength);
    press(across + 1, 3);
    waves.add(new float[] {beats, kickStrength, 3});
    bolts.add(new Bolt(kickStrength, false));
    cubeKicks.add(beats);
    sparseKick(kickStrength);

    flashX = random(max(hLen, T)); flashY = random(T);
    if (random(1) < 0.5) { flashX = random(T); flashY = random(max(vLen, T)); }
  }
  if (snares != seenSnares) {
    seenSnares = snares;
    snarePulse = 1;
    press(2, 5);
    waves.add(new float[] {beats, 0.5, 5});
    for (int i = 0; i < 2; i++) bolts.add(new Bolt(0.7, true));
    tick(2, 3);
    sparseSnare();
  }
  if (hats != seenHats) { seenHats = hats; tick(1, 6); sparseHat(); }
  pulse *= exp(-dt / 0.15);
  snarePulse *= exp(-dt / 0.1);
  float beatStep = dt * bpm / 60;
  beats += beatStep;
  pos += beatStep * tilesPerBeat * (reverse ? -1 : 1);
  if (auto && floor(beats / 32) != autoBeat) { autoBeat = floor(beats / 32); setLook((look + 1) % LOOKS.length); }
  wipe = min(1, wipe + dt / 0.7);
  for (int i = 0; i < 8; i++) {
    int c = target(i);
    float k = 1 - exp(-dt / 0.25);
    pal[i][0] += (red(c) - pal[i][0]) * k;
    pal[i][1] += (green(c) - pal[i][1]) * k;
    pal[i][2] += (blue(c) - pal[i][2]) * k;
  }

  panels();
  // The music away for 3 s (Show Control says so): fade to black over 2 s, and back when it's on.
  boolean away = live && !playing && now - quietSince > 3000;
  shown = constrain(shown + (away ? -dt / 2 : dt / 0.8), 0, 1);
  background(0);
  if (!blackout && shown > 0) {
    float dx = flipX ? -1 : 1, dy = flipY ? 1 : -1;
    // The new look takes the tiles nearest the corner first, sweeping out along both arms.
    float edge = wipe * (max(vLen, hLen) + T);
    if (wipe < 1) drawLook(lastLook, edge, 1e9, dx, dy);
    drawLook(look, -1e9, wipe < 1 ? edge : 1e9, dx, dy);
  }
  if (shown < 1) { fill(0, 255 * (1 - shown)); noStroke(); rect(0, 0, width, height); }
  if (flash) { fill(255); noStroke(); rect(0, 0, width, height); }
  if (grid && !blackout) drawGrid();
  if (edit) drawEdit();
  if (warping) drawPins();
  if (help) drawHelp(live);
}

// A look over the part of the L between `from` and `to` from the corner.
void drawLook(int l, float from, float to, float dx, float dy) {
  if (l >= FIELD) {
    fieldFrom = from;
    fieldTo = to;
    pushMatrix();
    translate(cx, cy);
    applyMatrix(dx, 0, 0, 0, dy, 0);
    noStroke();
    ldx = dx; ldy = dy;
    switch (LOOKS[l]) {  // by name, so taking one out doesn't move the rest
      case "Waves": drawWaves(); break;
      case "Shards": drawShards(); break;
      case "Lightning": drawLightning(); break;
      case "Cubes": drawCubes(); break;
      case "Relief": drawRelief(); break;
      case "Scanner": drawScanner(); break;
      case "Pop": drawPop(); break;
      case "Snake": drawSnake(); break;
      case "Glitch": drawGlitch(); break;
      case "Stars": drawStars(); break;
      case "Sonar": drawSonar(); break;
      case "Tunnel": drawTunnel(); break;
      default: drawRadar();
    }
    popMatrix();
    return;
  }
  for (int arm = 0; arm < 2; arm++) {
    if (arm == 0) setTurn(0, dx, dy, 0); else setTurn(dx, 0, 0, dy);
    drawArm(l, arm == 0 ? vLen : hLen, from, to);
  }
}

// ---- The whole-L looks, in L space: x along the bottom arm, y up the other, the corner at 0.

float fieldFrom, fieldTo;

// A polygon in L space, cut to each arm (and to the part of the L being drawn).
void lpoly(float[][] p) {
  float lo = max(0, fieldFrom);
  poly(box(p, lo, min(hLen, fieldTo), 0, T));
  poly(box(p, 0, T, lo, min(vLen, fieldTo)));
}
float[][] box(float[][] p, float x0, float x1, float y0, float y1) {
  if (x1 <= x0 || y1 <= y0) return new float[0][];
  return clip(clip(clip(clip(p, 1, 0, -x0), -1, 0, x1), 0, 1, -y0), 0, -1, y1);
}
float[][] rect4(float x0, float y0, float x1, float y1) { return new float[][] {{x0, y0}, {x1, y0}, {x1, y1}, {x0, y1}}; }
float reach() { return max(hLen, vLen); }

// L-shaped fronts out of the corner on every kick (and softer on the snare), out to the ends in
// three beats, each a bright core with a glowing tail; R sends them in.
void drawWaves() {
  int bg = #000000;
  for (int i = waves.size() - 1; i >= 0; i--) {
    float[] w = waves.get(i);
    float age = beats - w[0];
    if (age > 3.3) { waves.remove(i); continue; }
    float r = age / 3 * reach(), fade = constrain(age / 3, 0, 1);
    float core = T * (0.18 + 0.3 * w[1]), tail = T * 1.8;
    int c = col((int) w[2]), lit = lerpColor(c, bg, fade * fade);
    // Tail behind the front (toward where it came from), glowing down to the background.
    for (int k = 4; k >= 1; k--) {
      float len = tail * k / 4;
      fill(lerpColor(lit, bg, 0.45 + k * 0.12));
      band(reverse ? reach() - r : r - len, len + core);
    }
    fill(lerpColor(lit, col(6), w[1] * (1 - fade) * 0.5));
    band(reverse ? reach() - r - core : r, core);
  }
}

// Where max(x, y) is in [r, r + w]: the front's two legs.
void band(float r, float w) {
  r = max(0, r);
  lpoly(rect4(r, 0, r + w, r + w));
  lpoly(rect4(0, r, r + w, r + w));
}

// A wobbling mesh of flat-shaded triangles, colours drifting, lit up round a spot on each kick.
void drawShards() {
  float c = T / 3, t = nowS;
  int[] roles = {0, 1, 2, 5, 3, 6};
  fill(col(1));
  lpoly(rect4(0, 0, reach(), reach()));
  for (int arm = 0; arm < 2; arm++) {
    int ni = arm == 0 ? ceil(hLen / c) : 3, nj = arm == 0 ? 3 : ceil(vLen / c);
    for (int i = 0; i < ni; i++)
      for (int j = arm == 0 ? 0 : 3; j < nj; j++) {
        float[] p00 = node(i, j, c, t), p10 = node(i + 1, j, c, t), p01 = node(i, j + 1, c, t), p11 = node(i + 1, j + 1, c, t);
        float[][][] tris = (i + j) % 2 == 0 ? new float[][][] {{p00, p10, p11}, {p00, p11, p01}} : new float[][][] {{p00, p10, p01}, {p10, p11, p01}};
        for (int k = 0; k < 2; k++) {
          float n = constrain((noise(i * 0.31 + t * 0.12, j * 0.31 - t * 0.07, k * 3.1) - 0.5) * 2.6 + 0.5, 0, 0.999);
          int role = roles[constrain(floor(n * roles.length), 0, roles.length - 1)];
          float mx = (i + 0.5) * c, my = (j + 0.5) * c;
          float lit = pulse * exp(-dist(mx, my, flashX, flashY) / (T * 1.6));
          fill(lerpColor(col(role), col(6), constrain(lit, 0, 1)));
          lpoly(tris[k]);
        }
      }
  }
}
float[] node(int i, int j, float c, float t) {
  float jx = (noise(i * 0.7, j * 0.7, t * 0.25) - 0.5) * c * 0.5, jy = (noise(i * 0.7 + 40, j * 0.7, t * 0.25) - 0.5) * c * 0.5;
  return new float[] {i * c + jx, j * c + jy};
}

// Lightning through the whole L, end to end round the corner, with forks: a white-hot strike and a
// flash on each kick, forks on the snare, crackles of its own when the music's quiet.
void drawLightning() {
  float flashAmt = pulse > 0.6 ? (pulse - 0.6) / 0.4 : 0;
  int bg = lerpColor(#000000, col(4), flashAmt * flashAmt * 0.8);
  if (flashAmt > 0) { fill(bg); lpoly(rect4(0, 0, reach(), reach())); }
  if (random(1) < 0.01) bolts.add(new Bolt(0.35, false));
  bolts.removeIf(b -> nowS - b.born > 0.6);
  for (Bolt b : bolts) {  // oldest first, so a fresh strike is on top
    float age = nowS - b.born;
    if (age < 0.12 && random(1) < 0.3) continue;  // the flicker of a fresh strike
    float e = exp(-age / 0.14) * b.strength;
    stroke3(b.pts, T * 0.22, lerpColor(bg, col(3), e * 0.7));
    stroke3(b.pts, T * 0.09, lerpColor(bg, col(5), e));
    stroke3(b.pts, T * 0.035, lerpColor(bg, col(6), min(1, e * 1.4)));
  }
}

class Bolt {
  float born = nowS, strength;
  float[][] pts;
  // A whole strike runs the L end to end; a fork leaves it at a random point for a short way.
  Bolt(float strength, boolean fork) {
    this.strength = strength;
    ArrayList<float[]> p = new ArrayList<float[]>();
    float step = T / 3, h = T / 2;
    if (!fork) {
      for (float y = vLen; y > h; y -= step) p.add(new float[] {h + random(-0.38, 0.38) * T, y});
      for (float x = h; x < hLen; x += step) p.add(new float[] {x, h + random(-0.38, 0.38) * T});
      p.add(new float[] {hLen, h});
    } else {
      boolean down = random(1) < 0.5;
      float at = random(T, (down ? vLen : hLen) - T), dir = random(1) < 0.5 ? -1 : 1;
      for (int k = 0; k < 5; k++) {
        float along = at + dir * k * step * 0.8, side = h + (random(1) < 0.5 ? -1 : 1) * k * T * 0.1 + random(-0.15, 0.15) * T;
        p.add(down ? new float[] {side, along} : new float[] {along, side});
      }
    }
    pts = p.toArray(new float[0][]);
  }
}
ArrayList<Bolt> bolts = new ArrayList<Bolt>();

// A polyline w wide, in L space.
void stroke3(float[][] p, float w, int c) {
  fill(c);
  for (int i = 0; i + 1 < p.length; i++) {
    float[] A = p[i], B = p[i + 1];
    float dx = B[0] - A[0], dy = B[1] - A[1], n = max(0.001, sqrt(dx * dx + dy * dy));
    float nx = -dy / n * w / 2, ny = dx / n * w / 2;
    lpoly(new float[][] {{A[0] + nx, A[1] + ny}, {B[0] + nx, B[1] + ny}, {B[0] - nx, B[1] - ny}, {A[0] - nx, A[1] - ny}});
    lpoly(rect4(B[0] - w / 2, B[1] - w / 2, B[0] + w / 2, B[1] + w / 2));
  }
}

// Flat-shaded 3D cubes on the tiles' grid, spinning in a slow wave out of the corner; each kick
// punches them up and sends a ripple of extra spin out along both arms.
ArrayList<Float> cubeKicks = new ArrayList<Float>();
final float[][] CUBE = {{-1, -1, -1}, {1, -1, -1}, {1, 1, -1}, {-1, 1, -1}, {-1, -1, 1}, {1, -1, 1}, {1, 1, 1}, {-1, 1, 1}};
final int[][] FACES = {{4, 5, 6, 7}, {1, 0, 3, 2}, {5, 1, 2, 6}, {0, 4, 7, 3}, {7, 6, 2, 3}, {0, 1, 5, 4}};  // +z -z +x -x +y -y
final int[] FACE_ROLE = {3, 3, 1, 1, 6, 6};  // lit front, deep sides, pale top

void drawCubes() {
  cubeKicks.removeIf(k -> beats - k > 2.5);
  float s = T / across, run = reach() / 1.5;
  float lx = -0.35, ly = 0.55, lz = 0.76;  // the light, from above and in front
  int ni = ceil(hLen / s), nj = ceil(vLen / s);
  for (int j = 0; j < nj; j++)
    for (int i = 0; i < ni; i++) {
      if (i >= across && j >= across) break;  // only the L's two arms
      float x = (i + 0.5) * s, y = (j + 0.5) * s, D = max(x, y);
      float bump = 0;
      for (float k : cubeKicks) { float q = ((beats - k) * run - D) / (T * 0.7); bump += exp(-q * q); }
      float A = beats * HALF_PI * 0.5 - D / reach() * PI + bump * 1.1;
      float ca = cos(A), sa = sin(A), cb = cos(A * 0.7 + 0.6), sb = sin(A * 0.7 + 0.6);
      float size = s * 0.25 * (1 + 0.28 * pulse * exp(-D / reach()) + 0.18 * min(1, bump));
      float[][] v = new float[8][3];
      for (int n = 0; n < 8; n++) {
        float px = CUBE[n][0], py = CUBE[n][1], pz = CUBE[n][2];
        float y1 = py * ca - pz * sa, z1 = py * sa + pz * ca;   // about x
        float x2 = px * cb + z1 * sb, z2 = -px * sb + z1 * cb;   // about y
        v[n] = new float[] {x2, y1, z2};
      }
      for (int f = 0; f < 6; f++) {
        int[] q = FACES[f];
        float[] a = v[q[0]], b = v[q[1]], c = v[q[2]];
        float ux = b[0] - a[0], uy = b[1] - a[1], uz = b[2] - a[2], wx = c[0] - a[0], wy = c[1] - a[1], wz = c[2] - a[2];
        float nx = uy * wz - uz * wy, ny = uz * wx - ux * wz, nz = ux * wy - uy * wx, nl = sqrt(nx * nx + ny * ny + nz * nz);
        if (nz <= 0) continue;  // facing away
        float shade = 0.15 + 0.85 * max(0, (nx * lx + ny * ly + nz * lz) / nl);
        fill(lerpColor(col(0), lerpColor(col(FACE_ROLE[f]), col(6), 0.4 * min(1, bump)), shade));
        float[][] pts = new float[4][];
        for (int n = 0; n < 4; n++) {
          float k = 4 / (4 - v[q[n]][2]);  // a little perspective
          pts[n] = new float[] {x + v[q[n]][0] * size * k, y + v[q[n]][1] * size * k};
        }
        lpoly(pts);
      }
    }
}

// The L as a roof seen in perspective: each tile a block that can rise toward you or sink away.
// Every 32 beats: a flat roof that swells with each kick; the middle opens into a trench from the
// corner, its floor glowing on the kicks; it rises into shifting pillars; it settles flat again.
void drawRelief() {
  cubeKicks.removeIf(k -> beats - k > 2.5);
  float s = T / across, run = reach() / 1.5, F = 8 * s, low = -2.2;
  float vx = hLen * 0.45, vy = vLen * 0.45;  // where the eye is, over the empty corner of the L
  float ph = (beats % 32 + 32) % 32;
  float open = step(ph, 8, 10) * (1 - step(ph, 15, 17)), rise = step(ph, 16, 18) * (1 - step(ph, 23, 25));
  int floorC = lerpColor(col(0), col(5), 0.25 + 0.75 * pulse * open);
  fill(floorC);
  lpoly(rect4(0, 0, reach(), reach()));
  ArrayList<float[]> cells = new ArrayList<float[]>();  // x0, y0, height, kick lift
  int ni = ceil(hLen / s), nj = ceil(vLen / s);
  for (int j = 0; j < nj; j++)
    for (int i = 0; i < ni; i++) {
      if (i >= across && j >= across) break;
      float x = (i + 0.5) * s, y = (j + 0.5) * s, D = max(x, y);
      float lift = 0;
      for (float k : cubeKicks) { float q = ((beats - k) * run - D) / (T * 0.6); lift += exp(-q * q); }
      float h = 0.12 * sin(beats * PI / 4 + (i + j) * 0.45) + 0.5 * min(1.2, lift);
      // The trench: everything but the L's rim, from the corner out.
      boolean rim = i == 0 || j == 0 || (j < across && j == across - 1) || (i < across && i == across - 1) || i == ni - 1 || j == nj - 1;
      if (!rim) h = lerp(h, low * 0.95 + 0.3 * min(1, lift), constrain(open * 1.6 - D / reach() * 0.6, 0, 1));
      h = lerp(h, -0.4 + 1.5 * noise(i * 0.45, j * 0.45, beats * 0.12) + 0.4 * min(1, lift), rise);
      cells.add(new float[] {i * s, j * s, h, min(1, lift)});
    }
  cells.sort((a, b) -> Float.compare(a[2], b[2]));  // lowest first, so what stands taller covers it
  for (float[] c : cells) {
    float x0 = c[0], y0 = c[1], x1 = x0 + s, y1 = y0 + s, h = c[2];
    // The sides that face the eye, darker toward the bottom.
    float[][][] sides = {
      vx > x1 ? new float[][] {{x1, y0}, {x1, y1}} : null, vx < x0 ? new float[][] {{x0, y1}, {x0, y0}} : null,
      vy > y1 ? new float[][] {{x1, y1}, {x0, y1}} : null, vy < y0 ? new float[][] {{x0, y0}, {x1, y0}} : null,
    };
    for (int k = 0; k < 4; k++) {
      if (sides[k] == null || h <= low) continue;
      int base = col(k < 2 ? 2 : 1);
      for (int sl = 0; sl < 3; sl++) {
        float za = h + (low - h) * sl / 3, zb = h + (low - h) * (sl + 1) / 3;
        fill(lerpColor(base, col(0), 0.15 + sl * 0.3));
        float[] a = eye(sides[k][0], za, vx, vy, F, s), b = eye(sides[k][1], za, vx, vy, F, s);
        float[] cc = eye(sides[k][1], zb, vx, vy, F, s), d = eye(sides[k][0], zb, vx, vy, F, s);
        lpoly(new float[][] {a, b, cc, d});
      }
    }
    int top = lerpColor(floorC, lerpColor(col(2), col(3), constrain(h + 0.3, 0, 1)), constrain((h - low) / 2, 0, 1));
    fill(lerpColor(top, col(6), c[3] * 0.6));
    stroke(lerpColor(col(0), col(6), 0.3));
    strokeWeight(1);
    lpoly(new float[][] {eye(new float[] {x0, y0}, h, vx, vy, F, s), eye(new float[] {x1, y0}, h, vx, vy, F, s),
                         eye(new float[] {x1, y1}, h, vx, vy, F, s), eye(new float[] {x0, y1}, h, vx, vy, F, s)});
    noStroke();
  }
}

// A point of the roof at height h (in tiles, toward you), as the eye over (vx, vy) sees it.
float[] eye(float[] p, float h, float vx, float vy, float F, float s) {
  float k = F / (F - h * s);
  return new float[] {vx + (p[0] - vx) * k, vy + (p[1] - vy) * k};
}

float step(float x, float a, float b) {
  float t = constrain((x - a) / (b - a), 0, 1);
  return t * t * (3 - 2 * t);
}

// The point d along a closed path round its length.
float[] along(float[][] path, float d, float around) {
  d = ((d % around) + around) % around;
  for (int i = 0; i + 1 < path.length; i++) {
    float l = dist(path[i][0], path[i][1], path[i + 1][0], path[i + 1][1]);
    if (d <= l) return new float[] {lerp(path[i][0], path[i + 1][0], d / l), lerp(path[i][1], path[i + 1][1], d / l)};
    d -= l;
  }
  return path[0];
}

// Scanner: on black, thin L-shaped lines on a grid out from the corner. One scans out and back
// every 4 beats in sixteenth steps with a trail; a kick strobes the whole grid; a snare flashes
// two lines; a hat ticks one.
ArrayList<float[]> ticks = new ArrayList<float[]>();  // grid line, when, role

void tick(int n, int role) {
  int lines = max(2, floor(reach() / (T * 0.5)));
  for (int i = 0; i < n; i++) ticks.add(new float[] {(int) random(lines), nowS, role});
}

void drawScanner() {
  float gap = T * 0.5, w = 3;
  int lines = max(2, floor(reach() / gap));
  float strobe = pulse > 0.35 ? (pulse - 0.35) / 0.65 : 0;
  if (strobe > 0) {
    fill(lerpColor(#000000, col(3), strobe));
    for (int k = 1; k <= lines; k++) band(k * gap - w / 2, w);
  }
  ticks.removeIf(t -> nowS - t[1] > 0.25);
  for (float[] t : ticks) {
    fill(lerpColor(#000000, col((int) t[2]), 1 - (nowS - t[1]) / 0.25));
    band((t[0] + 1) * gap - w / 2, w);
  }
  int step = floor(beats * 4);
  for (int e = 3; e >= 0; e--) {  // the head and its echoes
    int at = Math.floorMod(step - e, 32), pos = at < 16 ? at : 32 - at;  // out over two beats... and back
    float d = (pos / 16.0) * (lines - 1) * gap + gap;
    fill(lerpColor(#000000, e == 0 ? col(6) : col(5), 1 - e / 4.0));
    band(d - (e == 0 ? 2.5 : 1.5), e == 0 ? 5 : 3);
  }
}

// ---- Sparse looks: mostly black, things appearing on the hits.

float ldx = 1, ldy = -1;  // the L's turn on screen, to stand shapes up in L space
ArrayList<float[]> pops = new ArrayList<float[]>();     // x, y, key, when, role
ArrayList<Float> rings = new ArrayList<Float>();        // the sonar's: the beat each went out on
ArrayList<float[]> slices = new ArrayList<float[]>();   // x0, y0, x1, y1, when, role

// A random spot on the L (in L space), on the tiles' grid.
float[] spot() {
  float s = T / across;
  boolean tall = random(1) < vLen / (vLen + hLen);
  int along = (int) random((tall ? vLen : hLen) / s), lane = (int) random(across);
  float a = (along + 0.5) * s, u = (lane + 0.5) * s;
  return tall ? new float[] {u, a} : new float[] {a, u};
}

void sparseKick(float k) {
  for (int i = 0; i < 3; i++) { float[] p = spot(); pops.add(new float[] {p[0], p[1], (int) random(4), nowS, i == 0 ? 6 : 3}); }
  rings.add(beats);
  float[] c = spot();
  boolean tall = c[0] < T && c[1] > T;
  float len = T * random(0.6, 1.6);
  slices.add(tall ? new float[] {0, c[1] - len / 2, T, c[1] + len / 2, nowS, 6} : new float[] {c[0] - len / 2, 0, c[0] + len / 2, T, nowS, 6});
}
void sparseSnare() {
  float[] p = spot();
  pops.add(new float[] {p[0], p[1], (int) random(4), nowS, 5});
}
void sparseHat() {
  float[] c = spot();
  float h = T * random(0.05, 0.15), w = T * random(0.2, 0.7);
  boolean tall = c[0] < T && c[1] > T;
  slices.add(tall ? new float[] {c[0] - w / 2, c[1], c[0] + w / 2, c[1] + h, nowS, 3} : new float[] {c[0], c[1] - w / 2, c[0] + h, c[1] + w / 2, nowS, 3});
}

// A TILES key at (x, y) in L space, size z, standing up on screen.
void keyAt(int k, float x, float y, float z) {
  float[][] pts = shapes[k], q = new float[pts.length][];
  for (int i = 0; i < pts.length; i++) q[i] = new float[] {x + (pts[i][0] - 31.4) / 64 * z * ldx, y + (pts[i][1] - 31.4) / 64 * z * ldy};
  lpoly(q);
}

// Pop: TILES keys popping up on the kicks (three) and snares (one), swelling in and fading.
void drawPop() {
  pops.removeIf(p -> nowS - p[3] > 0.7);
  for (float[] p : pops) {
    float age = nowS - p[3], grow = min(1, age / 0.07), fade = 1 - age / 0.7;
    fill(lerpColor(#000000, col((int) p[4]), fade));
    keyAt((int) p[2], p[0], p[1], T / across * (0.5 + 0.5 * grow + 0.25 * (1 - fade)));
  }
}

// Snake: a chain of tiles down the middle of the L and round the corner, a step each sixteenth;
// its head flashes white on the kick.
void drawSnake() {
  float h = T / 2, s = T / across;
  float[][] path = {{h, vLen}, {h, h}, {hLen, h}};
  float around = (vLen - h) + (hLen - h);
  int step = floor(beats * 4);
  for (int k = 7; k >= 0; k--) {
    float[] p = along(path, ((step - k) * s * 0.9) % around, around);
    float e = 1 - k / 8.0, z = s * (k == 0 ? 0.8 : 0.62);
    fill(k == 0 ? lerpColor(col(3), #FFFFFF, pulse) : lerpColor(#000000, col(k % 2 == 0 ? 3 : 5), e));
    lpoly(rect4(p[0] - z / 2, p[1] - z / 2, p[0] + z / 2, p[1] + z / 2));
  }
}

// Glitch: thin slices flickering on the hats, a big one cutting through on each kick.
void drawGlitch() {
  slices.removeIf(c -> nowS - c[4] > 0.12);
  for (float[] c : slices) {
    fill(random(1) < 0.15 ? #FFFFFF : col((int) c[5]));
    lpoly(rect4(c[0], c[1], c[2], c[3]));
  }
}

// ---- Bigger than the L: each of these is a scene round a point off it, seen through the L.

// The point things come from: out in the empty corner beside the L, a little past its middle.
float[] vanish() { return new float[] {T + (hLen - T) * 0.4, T + (vLen - T) * 0.4}; }

// A ring (centre, radius, width) as short bars, in L space.
void ringL(float x, float y, float r, float w) {
  int n = max(24, min(96, round(r / 12)));
  for (int i = 0; i < n; i++) {
    float a0 = i * TWO_PI / n, a1 = (i + 1) * TWO_PI / n;
    lpoly(new float[][] {{x + cos(a0) * (r - w / 2), y + sin(a0) * (r - w / 2)}, {x + cos(a1) * (r - w / 2), y + sin(a1) * (r - w / 2)},
                         {x + cos(a1) * (r + w / 2), y + sin(a1) * (r + w / 2)}, {x + cos(a0) * (r + w / 2), y + sin(a0) * (r + w / 2)}});
  }
}

// Stars: flying at you out of the vanishing point beside the L, streaking; faster on the kick.
float[][] stars;
void drawStars() {
  float[] v = vanish();
  float R = dist(0, 0, hLen, vLen), dt = 1 / max(30, frameRate), speed = (0.35 + 3 * pulse * kickAmt) * bpm / 120;
  if (stars == null) { stars = new float[240][]; for (int i = 0; i < stars.length; i++) stars[i] = new float[] {random(TWO_PI), random(0.05, 1), random(0.05, 1)}; }
  for (float[] st : stars) {
    st[2] -= dt * speed * st[2] * 1.6 + dt * 0.02;
    float was = st[2] * (1.35 + 0.5 * pulse);  // the streak: where it was a moment ago, longer on the kick
    float[] a = {v[0] + cos(st[0]) * st[1] * R * 0.12 / was, v[1] + sin(st[0]) * st[1] * R * 0.12 / was};
    float[] b = {v[0] + cos(st[0]) * st[1] * R * 0.12 / st[2], v[1] + sin(st[0]) * st[1] * R * 0.12 / st[2]};
    if (st[2] < 0.03 || dist(b[0], b[1], v[0], v[1]) > R * 1.2) { st[0] = random(TWO_PI); st[1] = random(0.05, 1); st[2] = 1; continue; }
    float near = constrain(1.2 - st[2], 0, 1);
    stroke3(new float[][] {a, b}, 2 + 4 * near, lerpColor(#000000, near > 0.6 ? col(6) : col(5), 0.35 + 0.65 * near));
  }
}

// Sonar: a ring out of the point beside the L on every kick, crossing the arms as arcs.
void drawSonar() {
  float[] v = vanish();
  float R = dist(0, 0, hLen, vLen);
  rings.removeIf(b -> beats - b > 3);
  for (float b : rings) {
    float t = (beats - b) / 3;
    fill(lerpColor(#000000, col(t < 0.15 ? 6 : 3), 1 - t));
    ringL(v[0], v[1], t * R, 4 + 8 * (1 - t));
  }
}

// Tunnel: square frames rushing out of a deep point beside the L, lines running back to it, a
// flash down it on the kick.
void drawTunnel() {
  float[] v = vanish();
  float R = dist(0, 0, hLen, vLen), small = T * 0.05;
  for (int k = 0; k < 4; k++) {  // the corridor's four corners running back
    float a = QUARTER_PI + k * HALF_PI;
    stroke3(new float[][] {v, {v[0] + cos(a) * R * 1.5, v[1] + sin(a) * R * 1.5}}, 1.5, lerpColor(#000000, col(2), 0.8));
  }
  for (int k = 0; k < 9; k++) {
    float f = (beats / 8 + k / 9.0) % 1, h = small * pow(R * 1.2 / small, f), w = 1 + 6 * f;  // a frame through every eight beats
    fill(lerpColor(#000000, col(f > 0.6 ? 6 : 3), min(1, f * 1.6) * (0.55 + 0.45 * pulse)));
    lpoly(rect4(v[0] - h, v[1] - h, v[0] + h, v[1] - h + w));
    lpoly(rect4(v[0] - h, v[1] + h - w, v[0] + h, v[1] + h));
    lpoly(rect4(v[0] - h, v[1] - h, v[0] - h + w, v[1] + h));
    lpoly(rect4(v[0] + h - w, v[1] - h, v[0] + h, v[1] + h));
  }
}

// Radar: a line right through a pivot beside the L, sweeping round once every two bars with an
// afterglow behind it (one half or the other always crosses the L), white on the kick.
void drawRadar() {
  float[] v = vanish();
  float R = dist(0, 0, hLen, vLen) * 1.3, a = beats * TWO_PI / 8;
  for (int i = 14; i >= 0; i--) {
    float b = a - i * 0.035, e = 1 - i / 15.0;
    float[][] line = {{v[0] - cos(b) * R, v[1] - sin(b) * R}, {v[0] + cos(b) * R, v[1] + sin(b) * R}};
    stroke3(line, i == 0 ? 3 + 3 * pulse : 2, i == 0 ? lerpColor(col(6), #FFFFFF, pulse) : lerpColor(#000000, col(3), e * e * 0.8));
  }
}

void setLook(int l) {
  if (l == look) return;
  lastLook = look;
  look = l;
  wipe = 0;
}

void setTurn(float a, float b, float c, float d) { m00 = a; m01 = b; m10 = c; m11 = d; }

// An arm's tiles, along d (from the corner) and across a (from the outer edge), for the tiles whose
// middle is between `from` and `to` along it. Everything is cut on the corner's diagonal (d >= a)
// and at the arm's end.
float armLen;
void drawArm(int l, float len, float from, float to) {
  if (len <= T) return;
  armLen = len;
  float s = T / across;
  float p = pos;
  pushMatrix();
  translate(cx, cy);
  applyMatrix(m00, m01, 0, m10, m11, 0);
  noStroke();
  int first = floor(p) - 1, last = ceil(p + len / s) + 1;
  for (int id = first; id <= last; id++) {
    float d = (id - p) * s;
    if (d > len || d + s < 0 || d + s / 2 < from || d + s / 2 >= to) continue;
    for (int u = 0; u < across; u++) tile(l, id, u, d, u * s, s);
  }
  popMatrix();
}

void tile(int l, int id, int u, float d, float a, float s) {
  float ox = d + s / 2, oy = a + s / 2;
  switch (l) {
    case 0: {  // the TILES keys
      int[] t = SEQ[Math.floorMod(10 * u - id, 12)];
      square(d, a, s, t[1]);
      fill(col(t[2]));
      model(shapes[t[0]], 31.4, 31.4, s * 0.66 * (1 + 0.5 * pulse * kickAmt) / 64, ox, oy, true);
      break;
    }
    case 1: {  // Sentia Es on dark, their colour changing tile to tile
      int bg = 0, fg = new int[] {3, 5, 6}[Math.floorMod(id + 2 * u, 3)];
      square(d, a, s, bg);
      float k = s * 0.8 * (1 + 0.4 * pulse * kickAmt) / 1175;
      fill(col(fg));
      model(new float[][] {{E_BLOCK[0], E_BLOCK[1]}, {E_BLOCK[2], E_BLOCK[1]}, {E_BLOCK[2], E_BLOCK[3]}, {E_BLOCK[0], E_BLOCK[3]}}, 676, 718, k, ox, oy, true);
      fill(col(bg));
      for (int cut = 0; cut < 2; cut++)
        for (int i = 0; i < 6; i++) {
          float y = cut * 322;
          model(new float[][] {{E_TOP[i][0], E_TOP[i][1] + y}, {E_TOP[i + 1][0], E_TOP[i + 1][1] + y},
                               {E_BOTTOM[i + 1][0], E_BOTTOM[i + 1][1] + y}, {E_BOTTOM[i][0], E_BOTTOM[i][1] + y}}, 676, 718, k, ox, oy, true);
        }
      break;
    }
    case 2: {  // 1113 marching along each lane, a gap after each
      int n = Math.floorMod(id + 2 * u, 5);
      square(d, a, s, Math.floorMod(id + u, 2) == 0 ? 0 : 1);
      if (n == 4) break;
      boolean three = n == 3;
      fill(col(three ? (snarePulse > 0.3 ? 6 : 5) : 3));
      model(three ? THREE : ONE, three ? 3 : 1.5, 5, s * 0.62 * (1 + 0.45 * pulse * kickAmt) / 10, ox, oy, true);
      break;
    }
    case 3: {  // chevrons into the corner, a light running down them each beat
      square(d, a, s, 0);
      float run = 1 - ((id / 8.0 + beats) % 1 + 1) % 1;
      float lit = max(pow(run, 4), pulse * 0.8);
      fill(lerpColor(lerpColor(#000000, col(1), 0.3), col(lit > 0.6 ? 4 : 3), lit));
      model(new float[][] {{-0.32, 0}, {0.04, -0.36}, {0.3, -0.36}, {-0.06, 0}, {0.3, 0.36}, {0.04, 0.36}}, 0, 0, s, ox, oy, false);
      break;
    }
    case 4: {  // TILES pads, pressed on the beat and fading
      square(d, a, s, 0);
      float[] hit = presses.get(id * 64L + u);
      float e = hit == null ? 0 : exp(-(nowS - hit[0]) / 0.4);
      fill(lerpColor(lerpColor(#000000, col(1), 0.22), col(hit == null ? 3 : (int) hit[1]), e));
      model(shapes[2], 31.2, 30.7, s * 0.8 * (1 + 0.12 * e) / 64, ox, oy, false);
      break;
    }
    case 5: {  // a checkerboard flipping over like cards, a wave into the corner each beat
      square(d, a, s, 0);
      float w = beats - id / 8.0 - u / 16.0, f = w - floor(w);
      boolean side = (Math.floorMod(floor(w), 2) == 0) ^ (Math.floorMod(id + u, 2) == 0);
      float sx = f < 0.25 ? abs(cos(f / 0.25 * PI)) : 1;
      if (f < 0.125) side = !side;  // still showing the side it's turning from
      fill(lerpColor(col(side ? 3 : 5), col(6), pulse * 0.5));
      float h = s * 0.44, hw = h * sx;
      poly(cut(new float[][] {{ox - hw, oy - h}, {ox + hw, oy - h}, {ox + hw, oy + h}, {ox - hw, oy + h}}));
      break;
    }
    default: {  // a ring here and there (one tile in five), each fading in, breathing, fading out on its own time
      int hash = (id * 73856093) ^ (u * 19349663);  // scattered, not in rows
      if (Math.floorMod(hash, 5) != 0) break;
      float t = ((beats + Math.floorMod(hash >> 3, 8) * 0.5) / 4) % 1;
      float env = step(t, 0, 0.25) * (1 - step(t, 0.6, 1));
      if (env <= 0.01) break;
      float breath = (1 + 0.08 * sin(t * TWO_PI * 2)) * (1 + 0.3 * pulse * kickAmt), th = s * (0.035 + 0.04 * pulse);
      fill(lerpColor(#000000, col(6), env));
      ring(ox, oy, s * 0.38 * breath, th);
      fill(lerpColor(#000000, col(Math.floorMod(id + u, 2) == 0 ? 3 : 5), env));
      ring(ox, oy, s * 0.22 * breath, th);
    }
  }
}

// A square ring, half-width r, as four bars.
void ring(float x, float y, float r, float th) {
  poly(cut(new float[][] {{x - r, y - r}, {x + r, y - r}, {x + r, y - r + th}, {x - r, y - r + th}}));
  poly(cut(new float[][] {{x - r, y + r - th}, {x + r, y + r - th}, {x + r, y + r}, {x - r, y + r}}));
  poly(cut(new float[][] {{x - r, y - r + th}, {x - r + th, y - r + th}, {x - r + th, y + r - th}, {x - r, y + r - th}}));
  poly(cut(new float[][] {{x + r - th, y - r + th}, {x + r, y - r + th}, {x + r, y + r - th}, {x + r - th, y + r - th}}));
}

// Pads pressed: n random tiles on the belt light in a role, held by their place on it.
void press(int n, int role) {
  int reach = ceil(max(vLen, hLen) / (T / across));
  for (int i = 0; i < n; i++) {
    int id = floor(pos) + (int) random(reach), u = (int) random(across);
    presses.put(id * 64L + u, new float[] {nowS, role});
  }
  presses.values().removeIf(v -> nowS - v[0] > 2);
}

// A tile's background.
void square(float d, float a, float s, int role) {
  if (role == 0 && look != 0) return;  // dark tiles stay black, so the L's shape isn't always there
  fill(col(role));
  poly(cut(new float[][] {{d, a}, {d + s + 0.5, a}, {d + s + 0.5, a + s + 0.5}, {d, a + s + 0.5}}));
}

// A shape in its own units: centred on (mx, my), scaled by k, at (ox, oy) on the arm; upright, it's
// turned back against the arm's turn (the inverse of a turn is its transpose) so it stands up.
void model(float[][] pts, float mx, float my, float k, float ox, float oy, boolean stand) {
  float[][] q = new float[pts.length][];
  for (int i = 0; i < pts.length; i++) {
    float x = (pts[i][0] - mx) * k, y = (pts[i][1] - my) * k;
    q[i] = stand && upright ? new float[] {ox + m00 * x + m10 * y, oy + m01 * x + m11 * y} : new float[] {ox + x, oy + y};
  }
  poly(cut(q));
}

// A polygon kept where d >= a and d <= the arm's length.
float[][] cut(float[][] p) {
  return clip(clip(p, 1, -1, 0), -1, 0, armLen);
}

// Keeps the side where nx * d + ny * a + c >= 0.
float[][] clip(float[][] p, float nx, float ny, float c) {
  ArrayList<float[]> out = new ArrayList<float[]>();
  for (int i = 0; i < p.length; i++) {
    float[] A = p[i], B = p[(i + 1) % p.length];
    float fa = nx * A[0] + ny * A[1] + c, fb = nx * B[0] + ny * B[1] + c;
    if (fa >= 0) out.add(A);
    if ((fa >= 0) != (fb >= 0)) {
      float t = fa / (fa - fb);
      out.add(new float[] {A[0] + (B[0] - A[0]) * t, A[1] + (B[1] - A[1]) * t});
    }
  }
  return out.toArray(new float[0][]);
}

void poly(float[][] p) {
  if (p.length < 3) return;
  boolean bend = k1 != 0 || k2 != 0;
  if (arm == null && !bend) {
    beginShape();
    for (float[] v : p) vertex(v[0], v[1]);
    endShape(CLOSE);
    return;
  }
  // Warped: long edges cut short (the lens bends them), each half of the shape through its own
  // arm's perspective, then the lens's bend undone.
  float dx = flipX ? -1 : 1, dy = flipY ? 1 : -1, most = bend ? T / 4 : 1e9;
  ArrayList<float[]> q = new ArrayList<float[]>();
  for (int i = 0; i < p.length; i++) {
    int j = (i + 1) % p.length;
    float ax = screenX(p[i][0], p[i][1]), ay = screenY(p[i][0], p[i][1]), bx = screenX(p[j][0], p[j][1]), by = screenY(p[j][0], p[j][1]);
    int n = max(1, ceil(dist(ax, ay, bx, by) / most));
    for (int k = 0; k < n; k++) {
      float x = lerp(ax, bx, k / (float) n), y = lerp(ay, by, k / (float) n);
      q.add(arm != null ? new float[] {(x - cx) * dx, (y - cy) * dy} : new float[] {x, y});
    }
  }
  float[][] all = q.toArray(new float[0][]);
  pushMatrix();
  resetMatrix();
  for (int h = 0; h < (arm != null ? 2 : 1); h++) {
    float[][] part = arm == null ? all : h == 0 ? clip(all, -1, 1, 0) : clip(all, 1, -1, 0);
    if (part.length < 3) continue;
    beginShape();
    for (float[] v : part) {
      float[] w = arm != null ? warpK(arm[h], v[0], v[1]) : v;
      if (bend) w = unbend(w[0], w[1]);
      vertex(w[0], w[1]);
    }
    endShape(CLOSE);
  }
  popMatrix();
}

// The L's six corners in L space.
float[][] lSpace() {
  return new float[][] {{0, 0}, {0, vLen}, {T, vLen}, {T, T}, {hLen, T}, {hLen, 0}};
}

// The lens's bend undone at a point of the picture, then each pin's shift given back (blended by
// nearness), so the corners stay where they were pinned.
float[] lensBend(float x, float y) {
  float R = dist(0, 0, width, height) / 2, ox = lensX * width, oy = lensY * height;
  float u = (x - ox) / R, v = (y - oy) / R, r2 = u * u + v * v, f = 1 + k1 * r2 + k2 * r2 * r2;
  return new float[] {ox + u * f * R, oy + v * f * R};
}
float[] unbend(float x, float y) {
  float[] b = lensBend(x, y);
  if (lensMiss == null) return b;
  float sw = 0, ex = 0, ey = 0;
  for (int i = 0; i < pins.length; i++) {
    float d2 = sq(x - pins[i][0]) + sq(y - pins[i][1]);
    if (d2 < 0.01) return pins[i];
    float k = 1 / d2;
    sw += k; ex += k * lensMiss[i][0]; ey += k * lensMiss[i][1];
  }
  return new float[] {b[0] + ex / sw, b[1] + ey / sw};
}

// Straight lines along the L and across its tiles, over the look, to tune the lens by.
void drawGrid() {
  float dx = flipX ? -1 : 1, dy = flipY ? 1 : -1, s = T / across, w = 2;
  fieldFrom = -1e9; fieldTo = 1e9;
  pushMatrix();
  translate(cx, cy);
  applyMatrix(dx, 0, 0, 0, dy, 0);
  noStroke();
  fill(255);
  for (float a = 0; a <= T + 0.5; a += s) {  // along both arms
    lpoly(rect4(0, a - w / 2, hLen, a + w / 2));
    lpoly(rect4(a - w / 2, 0, a + w / 2, vLen));
  }
  for (float d = 0; d <= hLen + 0.5; d += s) lpoly(rect4(d - w / 2, 0, d + w / 2, T));  // across them
  for (float d = 0; d <= vLen + 0.5; d += s) lpoly(rect4(0, d - w / 2, T, d + w / 2));
  popMatrix();
}

void panels() {
  lensMiss = null;
  if (pins != null && !edit && (k1 != 0 || k2 != 0)) {
    lensMiss = new float[pins.length][];
    for (int i = 0; i < pins.length; i++) { float[] b = lensBend(pins[i][0], pins[i][1]); lensMiss[i] = new float[] {pins[i][0] - b[0], pins[i][1] - b[1]}; }
  }
  if (pins == null || edit) { arm = null; armInv = null; return; }
  // The arms' lengths as the ceiling has them, so the tiles come out square.
  float[] real = proportions();
  if (real != null) { hLen = real[0]; vLen = real[1]; }
  float[][] l = lSpace();
  int[][] corners = {{0, 3, 2, 1}, {0, 5, 4, 3}};  // each arm's corners, round it
  arm = new float[2][];
  armInv = new float[2][];
  for (int k = 0; k < 2; k++) {
    float[][] from = new float[4][], to = new float[4][];
    for (int n = 0; n < 4; n++) { from[n] = l[corners[k][n]]; to[n] = pins[corners[k][n]]; }
    arm[k] = fitH(from, to);
    armInv[k] = fitH(to, from);
    if (arm[k] == null || armInv[k] == null) { arm = null; armInv = null; return; }
  }
}

// The L's true arm lengths (for its arm width T) as the pins have it on the ceiling: its far
// corner is where the two arm ends' edges meet; the inner corner's place in the box from the outer
// corner to there gives how long each arm is for its width (both arms as wide). Null if the pins
// don't make an L.
float[] proportions() {
  float[] far = meet(pins[1], pins[2], pins[5], pins[4]);
  if (far == null) return null;
  float[] back = homography(new float[][] {pins[0], pins[5], far, pins[1]}, new float[][] {{0, 0}, {1, 0}, {1, 1}, {0, 1}});
  if (back == null) return null;
  float[] in = warp(back, pins[3][0], pins[3][1]);
  if (!(in[0] > 0.01 && in[0] < 0.99 && in[1] > 0.01 && in[1] < 0.99)) return null;
  return new float[] {T / in[0], T / in[1], far[0], far[1]};
}

// Where the line through a and b meets the line through c and d (null if they run alongside).
float[] meet(float[] a, float[] b, float[] c, float[] d) {
  float x1 = b[0] - a[0], y1 = b[1] - a[1], x2 = d[0] - c[0], y2 = d[1] - c[1], den = x1 * y2 - y1 * x2;
  if (abs(den) < 1e-6) return null;
  float t = ((c[0] - a[0]) * y2 - (c[1] - a[1]) * x2) / den;
  return new float[] {a[0] + x1 * t, a[1] + y1 * t};
}

// The perspective that takes the points a nearest to b (least squares), in thousands of pixels so
// the sums stay well behaved; warpK applies it.
float[] fitH(float[][] a, float[][] b) {
  float K = 1000;
  double[][] m = new double[8][9];
  for (int i = 0; i < a.length; i++) {
    double x = a[i][0] / K, y = a[i][1] / K, u = b[i][0] / K, v = b[i][1] / K;
    double[][] rows = {{x, y, 1, 0, 0, 0, -u * x, -u * y, u}, {0, 0, 0, x, y, 1, -v * x, -v * y, v}};
    for (double[] r : rows)
      for (int c = 0; c < 8; c++)
        for (int k = 0; k < 9; k++) m[c][k] += r[c] * r[k];
  }
  for (int c = 0; c < 8; c++) {
    int best = c;
    for (int r = c + 1; r < 8; r++) if (Math.abs(m[r][c]) > Math.abs(m[best][c])) best = r;
    double[] t = m[c]; m[c] = m[best]; m[best] = t;
    if (Math.abs(m[c][c]) < 1e-12) return null;
    for (int r = 0; r < 8; r++) {
      if (r == c) continue;
      double f = m[r][c] / m[c][c];
      for (int k = c; k < 9; k++) m[r][k] -= f * m[c][k];
    }
  }
  float[] h = new float[9];
  for (int i = 0; i < 8; i++) h[i] = (float) (m[i][8] / m[i][i]);
  h[8] = 1;
  return h;
}
float[] warpK(float[] h, float x, float y) {
  float[] w = warp(h, x / 1000, y / 1000);
  return new float[] {w[0] * 1000, w[1] * 1000};
}

// ---- The warp

// The L's eight points where they are on the screen unwarped.
float[][] lPoints() {
  float dx = flipX ? -1 : 1, dy = flipY ? 1 : -1;
  float[][] l = lSpace();
  for (float[] p : l) { p[0] = cx + dx * p[0]; p[1] = cy + dy * p[1]; }
  return l;
}

// Pins saved by the four-pin warp: the six corners where it put them.
float[][] fromFour(float[][] four) {
  float dx = flipX ? -1 : 1, dy = flipY ? 1 : -1;
  float[][] old = {{cx, cy}, {cx, cy + dy * vLen}, {cx + dx * hLen, cy}, {cx + dx * T, cy + dy * T}};
  float[] h = homography(old, four);
  float[][] l = lPoints();
  if (h != null) for (int i = 0; i < l.length; i++) l[i] = warp(h, l[i][0], l[i][1]);
  return l;
}

float[] warp(float[] h, float x, float y) {
  float w = h[6] * x + h[7] * y + h[8];
  return new float[] {(h[0] * x + h[1] * y + h[2]) / w, (h[3] * x + h[4] * y + h[5]) / w};
}

// The perspective taking four points to four others (row by row, the last 1).
float[] homography(float[][] a, float[][] b) {
  float[][] m = new float[8][9];
  for (int i = 0; i < 4; i++) {
    float x = a[i][0], y = a[i][1], u = b[i][0], v = b[i][1];
    m[2 * i] = new float[] {x, y, 1, 0, 0, 0, -u * x, -u * y, u};
    m[2 * i + 1] = new float[] {0, 0, 0, x, y, 1, -v * x, -v * y, v};
  }
  for (int c = 0; c < 8; c++) {
    int best = c;
    for (int r = c + 1; r < 8; r++) if (abs(m[r][c]) > abs(m[best][c])) best = r;
    float[] t = m[c]; m[c] = m[best]; m[best] = t;
    if (abs(m[c][c]) < 1e-9) return null;
    for (int r = 0; r < 8; r++) {
      if (r == c) continue;
      float f = m[r][c] / m[c][c];
      for (int k = c; k < 9; k++) m[r][k] -= f * m[c][k];
    }
  }
  float[] h = new float[9];
  for (int i = 0; i < 8; i++) h[i] = m[i][8] / m[i][i];
  h[8] = 1;
  return h;
}

void drawPins() {
  if (pins == null) return;
  stroke(255, 160);
  strokeWeight(1);
  for (int i = 0; i < 6; i++) line(pins[i][0], pins[i][1], pins[(i + 1) % 6][0], pins[(i + 1) % 6][1]);
  String[] names = PIN_NAMES;
  textFont(font);
  for (int i = 0; i < pins.length; i++) {
    noFill();
    stroke(255);
    circle(pins[i][0], pins[i][1], 18);
    line(pins[i][0] - 12, pins[i][1], pins[i][0] + 12, pins[i][1]);
    line(pins[i][0], pins[i][1] - 12, pins[i][0], pins[i][1] + 12);
    noStroke();
    fill(255);
    text(names[i], pins[i][0] + 14, pins[i][1] - 10);
  }
}

// An SVG path of M, L, C and Z (absolute) as points, each curve in ten steps.
float[][] outline(String d) {
  String[] tok = splitTokens(d.replaceAll("([MLCZ])", " $1 "), " ,");
  ArrayList<float[]> pts = new ArrayList<float[]>();
  float x = 0, y = 0;
  char cmd = 'M';
  for (int i = 0; i < tok.length; ) {
    if (Character.isLetter(tok[i].charAt(0))) { cmd = tok[i].charAt(0); i++; continue; }
    if (cmd == 'C') {
      float[] c = new float[6];
      for (int k = 0; k < 6; k++) c[k] = float(tok[i + k]);
      for (int k = 1; k <= 10; k++) {
        float t = k / 10.0;
        pts.add(new float[] {bezierPoint(x, c[0], c[2], c[4], t), bezierPoint(y, c[1], c[3], c[5], t)});
      }
      x = c[4]; y = c[5]; i += 6;
    } else {
      x = float(tok[i]); y = float(tok[i + 1]); i += 2;
      pts.add(new float[] {x, y});
    }
  }
  return pts.toArray(new float[0][]);
}

// ---- Colours

int target(int role) {
  if (SCHEMES[scheme] != null) return SCHEMES[scheme][role];
  int a = scColours[0], b = scColours[1], c = scColours[2];
  switch (role) {
    case 0: return #000000;
    case 1: return lerpColor(#000000, a, 0.35);
    case 2: return lerpColor(#000000, lerpColor(a, b, 0.5), 0.6);
    case 3: return a;
    case 4: return lerpColor(a, #FFFFFF, 0.4);
    case 5: return b;
    case 6: return lerpColor(c, #FFFFFF, 0.6);
    default: return lerpColor(c, #000000, 0.5);
  }
}
// A role's colour; the bright ones flash up toward white on each kick, the dark ones stay dark.
int col(int role) {
  int c = color(pal[role][0], pal[role][1], pal[role][2]);
  float lift = role >= 2 ? constrain(pulse * 0.45 * kickAmt, 0, 0.75) : 0;
  return lift > 0.01 ? lerpColor(c, #FFFFFF, lift) : c;
}
float[] rgb(int c) { return new float[] {red(c), green(c), blue(c)}; }

// ---- Keys and the L's shape

void keyPressed() {
  if (key == TAB) setLook((look + 1) % LOOKS.length);
  else if (key >= '1' && key <= '6') scheme = key - '1';
  else if (key == 'h' || key == 'H') help = !help;
  else if (key == 'e' || key == 'E') { edit = !edit; warping = false; if (edit) cursor(); else noCursor(); }
  else if (key == 'w' || key == 'W') {
    warping = !warping;
    edit = false;
    if (warping && pins == null) pins = lPoints();
    if (warping) cursor(); else noCursor();
  }
  else if (key == BACKSPACE && warping) { pins = null; warping = false; noCursor(); }
  else if (key == 'a' || key == 'A') auto = !auto;
  else if (key == 'f' || key == 'F') { full = !full; help = true; }
  else if (key == 'd' || key == 'D') screen = screen % 3 + 1;
  else if (key == 'q' || key == 'Q') { low = !low; frameRate(low ? 30 : 60); help = true; }
  else if (key == '[') T = max(20, T - 4);
  else if (key == ']') T += 4;
  else if (key == '-') across = max(1, across - 1);
  else if (key == '=' || key == '+') across = min(8, across + 1);
  else if (key == ',') tilesPerBeat = max(0.125, tilesPerBeat / 2);
  else if (key == '.') tilesPerBeat = min(4, tilesPerBeat * 2);
  else if (key == 'r' || key == 'R') reverse = !reverse;
  else if (key == 'u' || key == 'U') upright = !upright;
  else if (key == 'x' || key == 'X') flipX = !flipX;
  else if (key == 'y' || key == 'Y') flipY = !flipY;
  else if (key == 'k' || key == 'K') { kickStrength = 1; kicks++; }
  else if (key == ESC) { key = 0; help = false; edit = false; noCursor(); return; }  // Esc doesn't quit mid-show
  else return;
  save();
}

// Handles in edit mode: the corner, the vertical arm's end, the horizontal arm's end, the width.
float[][] handles() {
  float dx = flipX ? -1 : 1, dy = flipY ? 1 : -1;
  return new float[][] {{cx, cy}, {cx + dx * T / 2, cy + dy * vLen}, {cx + dx * hLen, cy + dy * T / 2}, {cx + dx * T, cy + dy * T}};
}

void mousePressed() {
  if (warping && pins != null) {
    for (int i = 0; i < pins.length; i++) if (dist(mouseX, mouseY, pins[i][0], pins[i][1]) < 16) dragging = 10 + i;
    return;
  }
  if (!edit) return;
  float[][] h = handles();
  for (int i = 0; i < h.length; i++) if (dist(mouseX, mouseY, h[i][0], h[i][1]) < 14) dragging = i;
}

void mouseDragged() {
  if (dragging >= 10) { pins[dragging - 10] = new float[] {mouseX, mouseY}; return; }
  if (dragging == 0) { cx = mouseX; cy = mouseY; }
  else if (dragging == 1) vLen = max(T + 10, abs(mouseY - cy));
  else if (dragging == 2) hLen = max(T + 10, abs(mouseX - cx));
  else if (dragging == 3) T = max(20, (abs(mouseX - cx) + abs(mouseY - cy)) / 2);
}

void mouseReleased() {
  if (dragging >= 0) save();
  dragging = -1;
}

void drawEdit() {
  float dx = flipX ? -1 : 1, dy = flipY ? 1 : -1;
  noFill();
  stroke(255, 200);
  strokeWeight(1);
  beginShape();
  vertex(cx, cy);
  vertex(cx, cy + dy * vLen);
  vertex(cx + dx * T, cy + dy * vLen);
  vertex(cx + dx * T, cy + dy * T);
  vertex(cx + dx * hLen, cy + dy * T);
  vertex(cx + dx * hLen, cy);
  endShape(CLOSE);
  line(cx, cy, cx + dx * T, cy + dy * T);
  for (float[] p : handles()) {
    fill(255);
    noStroke();
    circle(p[0], p[1], 12);
  }
}

void drawHelp(boolean live) {
  String[] lines = {
    LOOKS[look] + " · " + SCHEME_NAMES[scheme] + " · " + nf(bpm, 0, 1) + " BPM · " + round(frameRate) + " fps · "
      + (live ? "Show Control" : "no Show Control: beating on its own"),
    "Tab  next look (" + (look + 1) + " of " + LOOKS.length + ")" + (auto ? "    A  changing every 32 beats (on)" : "    A  change every 32 beats"),
    "1-6  colours: Show Control, Sentia, Acid, Ice, Sunset, Mono",
    "[ ]  arm width        - =  tiles across (" + across + ")",
    ", .  tiles a beat (" + tilesPerBeat + ")      R  into / out of the corner",
    "U  shapes upright / turned with the belt      X Y  flip the L      K  a kick",
    "E  edit the L: drag the corner, the arms' ends, the width (flat, before the warp)",
    "W  warp onto the ceiling: drag each corner's pin onto it (Backspace: flat)",
    "F  full screen " + (full ? "on" : "off") + " on screen " + screen + " (D picks the screen), from the next start",
    "Q  low power " + (low ? "on: 30 fps, no smoothing (smoothing from the next start)" : "off") + "  for a slow machine",
  };
  textFont(font);
  fill(0, 190);
  noStroke();
  rect(16, 16, 860, 24 + lines.length * 22, 10);
  fill(255);
  for (int i = 0; i < lines.length; i++) text(lines[i], 30, 44 + i * 22);
}

// ---- Settings, kept in data/settings.json

void save() {
  announceNow = true;
  JSONObject j = new JSONObject();
  j.setFloat("cx", cx); j.setFloat("cy", cy); j.setFloat("vLen", vLen); j.setFloat("hLen", hLen); j.setFloat("T", T);
  j.setBoolean("flipX", flipX); j.setBoolean("flipY", flipY); j.setBoolean("reverse", reverse); j.setBoolean("upright", upright);
  j.setInt("across", across); j.setInt("scheme", scheme); j.setFloat("tilesPerBeat", tilesPerBeat);
  j.setInt("look", look); j.setBoolean("auto", auto); j.setBoolean("full", full); j.setInt("screen", screen); j.setBoolean("low", low);
  if (pins != null) {
    JSONArray a = new JSONArray();
    for (float[] p : pins) { a.append(p[0]); a.append(p[1]); }
    j.setJSONArray("pins", a);
  }
  j.setFloat("kickAmt", kickAmt);
  j.setFloat("k1", k1); j.setFloat("k2", k2); j.setFloat("lensX", lensX); j.setFloat("lensY", lensY);
  saveJSONObject(j, settingsFile());
}

void load() {
  if (!new File(settingsFile()).exists()) return;
  JSONObject j = loadJSONObject(settingsFile());
  cx = j.getFloat("cx", cx); cy = j.getFloat("cy", cy); vLen = j.getFloat("vLen", vLen); hLen = j.getFloat("hLen", hLen); T = j.getFloat("T", T);
  flipX = j.getBoolean("flipX", flipX); flipY = j.getBoolean("flipY", flipY); reverse = j.getBoolean("reverse", reverse);
  upright = j.getBoolean("upright", upright); across = j.getInt("across", across); scheme = j.getInt("scheme", scheme);
  tilesPerBeat = j.getFloat("tilesPerBeat", tilesPerBeat);
  look = j.getInt("look", look); lastLook = look; auto = j.getBoolean("auto", auto);
  full = j.getBoolean("full", full); screen = j.getInt("screen", screen); low = j.getBoolean("low", low);
  kickAmt = j.getFloat("kickAmt", 1);
  k1 = j.getFloat("k1", 0); k2 = j.getFloat("k2", 0); lensX = j.getFloat("lensX", 0.5); lensY = j.getFloat("lensY", 0.5);
  JSONArray a = j.hasKey("pins") ? j.getJSONArray("pins") : null;
  if (a != null && (a.size() == 8 || a.size() >= 12)) {
    float[][] p = new float[a.size() / 2][];
    for (int i = 0; i < p.length; i++) p[i] = new float[] {a.getFloat(2 * i), a.getFloat(2 * i + 1)};
    pins = p.length == 4 ? fromFour(p) : java.util.Arrays.copyOf(p, 6);
  }
}

// ---- Show Control

// Show Control's own screen for this sketch: /tb/... commands (applied between frames), and this
// sketch's state in its announcement so that screen shows it.
java.util.concurrent.ConcurrentLinkedQueue<Object[]> remote = new java.util.concurrent.ConcurrentLinkedQueue<Object[]>();
volatile boolean announceNow;

void command(String a, float[] v) {
  int i = round(v[0]);
  if (a.equals("/tb/look")) setLook(constrain(i, 0, LOOKS.length - 1));
  else if (a.equals("/tb/next")) setLook((look + 1) % LOOKS.length);
  else if (a.equals("/tb/scheme")) scheme = constrain(i, 0, SCHEME_NAMES.length - 1);
  else if (a.equals("/tb/auto")) auto = i != 0;
  else if (a.equals("/tb/across")) across = constrain(i, 1, 8);
  else if (a.equals("/tb/speed")) tilesPerBeat = constrain(v[0], 0.125, 4);
  else if (a.equals("/tb/reverse")) reverse = i != 0;
  else if (a.equals("/tb/upright")) upright = i != 0;
  else if (a.equals("/tb/flip")) { flipX = i != 0; flipY = round(v[1]) != 0; }
  else if (a.equals("/tb/low")) { low = i != 0; frameRate(low ? 30 : 60); }
  else if (a.equals("/tb/guides")) { warping = i != 0; if (warping && pins == null) pins = lPoints(); }
  else if (a.equals("/tb/flat")) { pins = null; warping = false; }
  else if (a.equals("/tb/lens")) { k1 = v[0]; k2 = v[1]; lensX = v[2]; lensY = v[3]; }
  else if (a.equals("/tb/grid")) grid = i != 0;
  else if (a.equals("/tb/kick")) kickAmt = constrain(v[0], 0, 2);
  else if (a.equals("/tb/pins")) {
    float[][] p = new float[6][];
    for (int k = 0; k < 6; k++) p[k] = new float[] {v[2 * k] * width, v[2 * k + 1] * height};
    pins = p;
  }
  else if (a.equals("/tb/shape")) { cx = v[0] * width; cy = v[1] * height; vLen = v[2] * height; hLen = v[3] * width; T = max(20, v[4] * height); }
  else return;
  save();
}

// What Show Control's screen shows: everything set here, the window's size, the frame rate.
String state() {
  JSONObject j = new JSONObject();
  j.setString("name", hostName() + (oscPort == 7000 ? "" : " " + (oscPort - 6999)));
  j.setInt("look", look); j.setInt("scheme", scheme); j.setBoolean("auto", auto); j.setInt("across", across);
  j.setFloat("speed", tilesPerBeat); j.setBoolean("reverse", reverse); j.setBoolean("upright", upright);
  j.setBoolean("flipX", flipX); j.setBoolean("flipY", flipY); j.setBoolean("low", low); j.setBoolean("guides", warping);
  j.setInt("w", width); j.setInt("h", height); j.setInt("fps", round(frameRate));
  j.setBoolean("grid", grid);
  j.setFloat("kick", kickAmt);
  JSONArray ln = new JSONArray();
  for (float f : new float[] {k1, k2, lensX, lensY}) ln.append(f);
  j.setJSONArray("lens", ln);
  JSONArray looks = new JSONArray(), schemes = new JSONArray(), shape = new JSONArray();
  for (String l : LOOKS) looks.append(l);
  for (String c : SCHEME_NAMES) schemes.append(c);
  for (float f : new float[] {cx / width, cy / height, vLen / height, hLen / width, T / height}) shape.append(f);
  j.setJSONArray("looks", looks); j.setJSONArray("schemes", schemes); j.setJSONArray("shape", shape);
  if (pins != null) {
    JSONArray a = new JSONArray();
    for (float[] p : pins) { a.append(p[0] / width); a.append(p[1] / height); }
    j.setJSONArray("pins", a);
  }
  return j.format(-1);
}

String host;
String hostName() {
  if (host == null) try { host = InetAddress.getLocalHost().getHostName().replaceAll("\\.local$", ""); } catch (Exception e) { host = "Projector"; }
  return host;
}

// Every 2 s: "SCOSC <port>" by broadcast, so Show Control on any Mac on the network sends here.
class Announce extends Thread {
  Announce() { setDaemon(true); }
  public void run() {
    try {
      DatagramSocket s = new DatagramSocket();
      s.setBroadcast(true);
      InetAddress all = InetAddress.getByName("255.255.255.255");
      while (true) {
        byte[] hello = ("SCOSC " + oscPort + " " + state()).getBytes("UTF-8");
        s.send(new DatagramPacket(hello, hello.length, all, ANNOUNCE_PORT));
        announceNow = false;
        for (int t = 0; t < 20 && !announceNow; t++) Thread.sleep(100);  // every 2 s, or at once after a change
      }
    } catch (Exception e) {
      println("Announce: " + e.getMessage());
    }
  }
}

// OSC in: /sc/kick, /sc/snare, /sc/bpm, /sc/colour1-3, /sc/blackout, /sc/flash.
class OscIn extends Thread {
  OscIn() { setDaemon(true); }

  public void run() {
    try {
      DatagramSocket s = oscIn;
      if (s == null) { println("OSC: no free port from 7000"); return; }
      byte[] buf = new byte[1536];
      while (true) {
        DatagramPacket p = new DatagramPacket(buf, buf.length);
        s.receive(p);
        take(buf, p.getLength());
      }
    } catch (Exception e) {
      println("OSC: can't listen on " + oscPort + " (" + e.getMessage() + ")");
    }
  }

  int at;
  String text(byte[] b, int n) {
    int start = at;
    while (at < n && b[at] != 0) at++;
    String s = new String(b, start, at - start);
    at = (at + 4) & ~3;
    return s;
  }
  float number(byte[] b, char type) {
    int v = (b[at] & 255) << 24 | (b[at + 1] & 255) << 16 | (b[at + 2] & 255) << 8 | (b[at + 3] & 255);
    at += 4;
    return type == 'f' ? Float.intBitsToFloat(v) : v;
  }

  void take(byte[] b, int n) {
    at = 0;
    String address = text(b, n), types = at < n ? text(b, n) : ",";
    float[] args = new float[16];
    for (int i = 1; i < types.length() && i <= 16 && at + 4 <= n; i++) {
      char t = types.charAt(i);
      if (t != 'f' && t != 'i') break;
      args[i - 1] = number(b, t);
    }
    if (address.startsWith("/tb/")) { remote.add(new Object[] {address, args}); return; }
    oscAt = millis();
    if (address.equals("/sc/kick")) { kickStrength = constrain(args[0], 0.3, 1); kicks++; }
    else if (address.equals("/sc/snare")) snares++;
    else if (address.equals("/sc/hat")) hats++;
    else if (address.equals("/sc/bpm") && args[0] > 40) bpm = args[0];
    else if (address.equals("/sc/blackout")) blackout = args[0] != 0;
    else if (address.equals("/sc/playing")) {
      boolean on = args[0] != 0;
      if (!on && playing) quietSince = millis();
      playing = on;
    }
    else if (address.equals("/sc/flash")) flash = args[0] != 0;
    else if (address.startsWith("/sc/colour")) {
      int i = address.charAt(address.length() - 1) - '1';
      if (i >= 0 && i < 3) scColours[i] = color(args[0] * 255, args[1] * 255, args[2] * 255);
    }
  }
}
