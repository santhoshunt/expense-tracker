#version 460 core
precision highp float;
#include <flutter/runtime_effect.glsl>
#include "planets_noise.glsl"
uniform vec2 uC;
uniform float uR;
uniform float uAa;    // one screen pixel, in radii
uniform float uIce;   // 1 a crystal, 0 a rock
uniform float uSeed;
uniform float uLod;
uniform float uDim;
uniform float uShow;
uniform vec3 uM0;     // its own turn: its axes seen from here
uniform vec3 uM1;
uniform vec3 uM2;
uniform vec3 uL;      // towards the light
uniform vec3 uCol;
uniform vec3 uLc;
uniform sampler2D uGround;  // the painted moon: its pits and bumps
out vec4 fragColor;
// A rock or a crystal seen up close: a body cut by eighteen flat sides, each at
// its own distance. A rock's sides melt into each other and carry the moon's
// pits; a crystal keeps its edges.
const vec2 BASE = vec2(1024., 512.), SHEET = vec2(1540., 1024.);
vec2 spot(vec2 u, float l) {
  float k = exp2(-l);
  vec2 s = BASE * k;
  float x0 = l < .5 ? 0. : BASE.x + 2., y0 = l < .5 ? 0. : BASE.y * (1. - 2. * k);
  return vec2(x0 + 1. + fract(u.x) * s.x, y0 + clamp(u.y * s.y, .5, s.y - .5));
}
void main() {
  vec2 q = (FlutterFragCoord().xy - uC) / uR;
  q.y = -q.y;
  vec3 st = mix(vec3(1.), vec3(.5, 1.9, .6), uIce);
  vec3 o = (uM0 * q.x + uM1 * q.y) / st, d = uM2 / st, soft = vec3(0.), hard = vec3(0., 1., 0.);
  // most of a slanting crystal's square is empty: no sides to work out there
  vec3 c = o - d * (dot(o, d) / dot(d, d));
  float top = 9., low = -9.;
  fragColor = vec4(0.);
  if (dot(c, c) < 2.6) for (int i = 0; i < 18; i++) {
    float f = float(i), y = 1. - (f + .5) / 9., r = sqrt(max(1. - y * y, 0.)), a = f * 2.39996 + uSeed;
    vec3 h = vec3(h3(vec3(f, 1., floor(uSeed))), h3(vec3(f, 5., floor(uSeed))), h3(vec3(f, 9., floor(uSeed))));
    vec3 n = normalize(vec3(cos(a) * r, y, sin(a) * r) + (h - .5) * .55);
    float cut = .70 + .36 * h.x, along = dot(n, d);
    // a side seen edge-on keeps the way it faces, or it cuts away the whole rock
    float z = (cut - dot(n, o)) / (along > 0. ? max(along, 1e-3) : min(along, -1e-3));
    if (along > 0.) {
      soft += n / st * exp(-clamp(z, -2., 2.) * 9.);
      if (z < top) {
        top = z;
        hard = n / st;
      }
    } else {
      low = max(low, z);
    }
  }
  if (low < top && top < 8.5) {
  float al = clamp((top - low) / (uAa * 3. + .02), 0., 1.) * uShow;
  vec3 p = o + d * top, s = normalize(p), g = normalize(mix(normalize(soft + hard * 1e-4), normalize(hard), .30 + .55 * uIce));
  // broad dents that no two rocks share
  vec3 e = p * 2.3 + uSeed * 1.7;
  g = normalize(g + (vec3(vn(e), vn(e + 9.), vn(e + 21.)) - .5) * 1.1 * (1. - uIce));

  vec2 u = vec2(atan(s.z, s.x) / 6.2831853 + .5 + uSeed * .137, acos(clamp(s.y, -1., 1.)) / 3.1415927);
  float l0 = floor(uLod), l1 = min(l0 + 1., 4.);
  vec2 p0 = spot(u, l0), p1 = spot(u, l1), down = vec2(0., BASE.y);
  vec3 A = mix(texture(uGround, p0 / SHEET).rgb, texture(uGround, p1 / SHEET).rgb, uLod - l0);
  vec3 B = mix(texture(uGround, (p0 + down) / SHEET).rgb, texture(uGround, (p1 + down) / SHEET).rgb, uLod - l0);
  vec2 v = B.xy * 2. - 1.;
  v = v / max(1. - abs(v), .05);
  float sb = max(length(s.xz), 1e-2), ca = s.x / sb, sa = s.z / sb;
  g = normalize(g - (vec3(-sa, 0., ca) * v.x + vec3(ca * s.y, -sb, sa * s.y) * v.y) * mix(1.4, .3, uIce));
  // a crystal has fine lines along its length instead of pits
  float vein = fbm(p * vec3(7., 1.4, 7.) + uSeed);
  g = normalize(g + vec3(vein - .47, 0., vn(p * vec3(11., 2., 11.) + 5.) - .5) * 1.1 * uIce);
  vec3 n = vec3(dot(uM0, g), dot(uM1, g), dot(uM2, g));

  float day = max(dot(n, uL), 0.), spot1 = max(reflect(-uL, n).z, 0.), rim = 1. - max(n.z, 0.);
  float dust = .50 + 1.05 * A.r - .12 * (1. - smoothstep(.0, .5, B.z));
  vec3 rock = (mix(uCol, vec3(.6), .25) * (.05 + 1.35 * day) * uLc * uDim + uCol * .04) * dust;
  vec3 ice = mix(uCol, vec3(.75, .9, 1.), .6) * (.16 + .9 * day) * uLc + pow(spot1, 26.) * 1.1 + vec3(.10, .26, .42) * rim * rim;
  ice *= .42 + 1.05 * vein;
  fragColor = vec4(sqrt(clamp(mix(rock, ice, uIce), 0., 1.)) * al, al);
  }
}
