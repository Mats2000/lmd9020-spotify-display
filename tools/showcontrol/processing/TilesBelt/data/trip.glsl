// Trip: posterised liquid bands flowing along the L, folded on the corner's diagonal.
#ifdef GL_ES
precision mediump float;
#endif
#define PROCESSING_COLOR_SHADER

uniform vec2 resolution;
uniform float density;
uniform float T;
uniform float beats;
uniform float pulse;
uniform float shift;
uniform vec3 pal[6];
// Screen back to L space for each arm (in thousands of pixels): the tall one, the bottom one.
uniform vec3 a0x, a0y, a0w, a1x, a1y, a1w;

vec2 back(vec3 x, vec3 y, vec3 w, vec2 p) {
  vec3 q = vec3(p / 1000.0, 1.0);
  return vec2(dot(x, q), dot(y, q)) / dot(w, q) * 1000.0;
}

// The lens's bend (k1, k2 round lensC), and each pin's shift given back; on: 0 off, 1 bend, 2 both.
uniform vec2 lensK, lensC;
uniform float lensR, lensOn;
uniform vec2 pinsS[6];
uniform vec2 lensMiss[6];

vec2 unbend(vec2 s) {
  vec2 d = (s - lensC) / lensR;
  float r2 = dot(d, d);
  vec2 b = lensC + d * (1.0 + lensK.x * r2 + lensK.y * r2 * r2) * lensR;
  if (lensOn < 1.5) return b;
  vec2 e = vec2(0.0);
  float sw = 0.0;
  for (int i = 0; i < 6; i++) {
    vec2 q = s - pinsS[i];
    float k = 1.0 / max(dot(q, q), 0.01);
    sw += k;
    e += k * lensMiss[i];
  }
  return b + e / sw;
}

// Through the six colours and back, one band each.
vec3 ramp(float x) {
  float k = mod(floor(x), 10.0);
  float i = k < 6.0 ? k : 10.0 - k;
  if (i < 0.5) return pal[0];
  if (i < 1.5) return pal[1];
  if (i < 2.5) return pal[2];
  if (i < 3.5) return pal[3];
  if (i < 4.5) return pal[4];
  return pal[5];
}

void main() {
  vec2 p = vec2(gl_FragCoord.x, resolution.y * density - gl_FragCoord.y) / density;
  if (lensOn > 0.5) {  // the picture before the lens fix: the point that lands here
    vec2 s = p;
    for (int k = 0; k < 5; k++) s -= unbend(s) - p;
    p = s;
  }
  // The tall arm's side of the corner's diagonal, or the bottom one's.
  vec2 q = back(a0x, a0y, a0w, p);
  if (q.y < q.x) q = back(a1x, a1y, a1w, p);
  // Along the L and across it, the same on both arms: the corner is a mirror.
  float u = max(q.x, q.y) / T, v = min(q.x, q.y) / T;
  float t = beats;
  u *= 1.0 - 0.18 * pulse;
  float a = sin(u * 0.9 - t * 1.3 + sin(v * 6.283 + t * 0.7) * 1.5);
  float b = sin(length(vec2(u - 3.0 - 2.5 * sin(t * 0.37), (v - 0.5) * 2.0)) * 2.2 - t * 2.0);
  float c = sin(u * 0.5 + v * 2.0 + sin(u * 0.3 - t) * 2.0);
  float f = (a + b + c) * 2.2 + shift + u * 0.15 - t * 0.5;
  gl_FragColor = vec4(ramp(f), 1.0);
}
