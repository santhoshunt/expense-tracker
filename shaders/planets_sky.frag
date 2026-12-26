#version 460 core
precision highp float;
#include <flutter/runtime_effect.glsl>
#include "planets_noise.glsl"
uniform vec2 uC;      // where the scene's middle is on screen
uniform float uS;     // the lens
uniform vec3 uRt;
uniform vec3 uUp;
uniform vec3 uFw;
uniform vec3 uHue;
uniform vec2 uHole;   // where the black hole is
uniform float uRing;  // how far out it bends the stars
uniform float uT;
uniform float uFlash;
uniform float uRush;
uniform float uLayers;
uniform vec2 uSize;   // of the painted sky
uniform sampler2D uSky;
out vec4 fragColor;
void main() {
  vec2 px = FlutterFragCoord().xy, u = (px - uC) / uS;
  u.y = -u.y;
  vec2 w = u - uHole;
  u = uHole + w * (1. - min(uRing * uRing / max(dot(w, w), 1e-5), 40.));
  vec3 d = normalize(uRt * u.x * 1.07 + uUp * u.y - uFw * 1.7435);
  vec2 m = vec2(atan(d.z, d.x) / 6.2831853 + .5, acos(clamp(d.y, -1., 1.)) / 3.1415927);
  vec3 col = texture(uSky, (.5 + m * (uSize - 1.)) / uSize).rgb;
  col *= col;
  col = mix(col, col * uHue, .8);
  for (int k = 0; k < 3; k++) {
    float fk = float(k), on = step(fk, uLayers - .5);
    float z = k == 0 ? 26. : (k == 1 ? 62. : 120.), lim = k == 0 ? .975 : (k == 1 ? .950 : .930);
    float wide = k == 0 ? .055 : (k == 1 ? .11 : .17);
    vec3 g = d * z, i = floor(g), f = fract(g) - .5;
    float r = h3(i + fk * 7.);
    if (r > lim) {
      vec3 v = f - (vec3(h3(i + 3.), h3(i + 5.), h3(i + 9.)) - .5) * .6;
      float p = (r - lim) / (1. - lim), b = 1. - smoothstep(0., wide, length(v));
      vec3 tint = mix(vec3(.55, .72, 1.), vec3(1., .78, .55), h3(i + 1.));
      float tw = .72 + .28 * sin(uT * (1. + r * 3.) + r * 90.);
      if (k == 0) {
        float x = abs(dot(v, uRt)), y = abs(dot(v, uUp));
        b += (exp(-x * 95.) * exp(-y * 13.) + exp(-y * 95.) * exp(-x * 13.)) * .55 * p;
      }
      col += tint * b * (.25 + p) * tw * (k == 0 ? 1.5 : .9) * (1. - uRush) * on;
    }
  }
  col += (h3(vec3(px, 1.)) - .5) / 255.;
  fragColor = vec4(clamp(tone(max(col, 0.) * .98) + uFlash, 0., 1.), 1.);
}
