#version 460 core
precision highp float;
#include <flutter/runtime_effect.glsl>
#include "planets_noise.glsl"
uniform vec2 uC;     // centre on screen
uniform float uR;    // radius on screen
uniform float uAa;   // one screen pixel, in radii
uniform float uLod;  // which size of the painted picture suits this radius
uniform float uKind;
uniform float uGloss;
uniform float uT;
uniform float uFlash;
uniform float uDim;
uniform float uFill;
uniform vec3 uM0;    // the world's own turn: its axes seen from here
uniform vec3 uM1;
uniform vec3 uM2;
uniform vec3 uSun;   // where the star is, in radii, x right, y up, z to you
uniform vec3 uCol;
uniform vec3 uLc;    // colour of the star's light
uniform sampler2D uWorld;
uniform sampler2D uClouds;
out vec4 fragColor;

// A world's picture holds each size twice as small as the one before it, with
// a spare column on both sides so it joins up. Colour is the upper half, shape
// the lower half.
const vec2 BASE = vec2(1024., 512.);
vec2 spot(vec2 u, float l) {
  float k = exp2(-l);
  vec2 s = BASE * k;
  float x0 = l < .5 ? 0. : BASE.x + 2., y0 = l < .5 ? 0. : BASE.y * (1. - 2. * k);
  return vec2(x0 + 1. + fract(u.x) * s.x, y0 + clamp(u.y * s.y, .5, s.y - .5));
}
const vec2 SHEET = vec2(1540., 1024.);
vec2 flat2(vec3 s) {
  return vec2(atan(s.z, s.x) / 6.2831853 + .5, acos(clamp(s.y, -1., 1.)) / 3.1415927);
}

void main() {
  vec2 q = (FlutterFragCoord().xy - uC) / uR;
  q.y = -q.y;
  float d = min(length(q), 1.), al = 1. - smoothstep(1. - uAa, 1., length(q));
  vec3 n = vec3(q, sqrt(max(1. - d * d, 0.)));
  vec3 s = normalize(uM0 * n.x + uM1 * n.y + uM2 * n.z);
  vec2 u = flat2(s);
  float l0 = floor(uLod), lf = uLod - l0, l1 = min(l0 + 1., 4.);
  vec2 p0 = spot(u, l0), p1 = spot(u, l1), low = vec2(0., BASE.y);
  vec3 A = mix(texture(uWorld, p0 / SHEET).rgb, texture(uWorld, p1 / SHEET).rgb, lf);
  vec3 B = mix(texture(uWorld, (p0 + low) / SHEET).rgb, texture(uWorld, (p1 + low) / SHEET).rgb, lf);

  // the ground's own tilt
  vec2 v = B.xy * 2. - 1.;
  v = v / max(1. - abs(v), .02);
  float sb = max(length(s.xz), 1e-3), ca = s.x / sb, sa = s.z / sb;
  vec3 g = normalize(s - vec3(-sa, 0., ca) * v.x - vec3(ca * s.y, -sb, sa * s.y) * v.y);
  vec3 nb = vec3(dot(uM0, g), dot(uM1, g), dot(uM2, g));

  vec3 S = normalize(uSun - n), L = normalize(S + vec3(0., uFill * .3, uFill));
  float day = dot(n, S), k = smoothstep(-.10, .95, dot(nb, L)), night = 1. - smoothstep(-.12, .22, dot(n, L));
  vec3 c = A * A * .35 + A * .65;
  float gloss = uGloss, light = B.z;
  bool sea = uKind > 1.5 && uKind < 2.5;
  if (sea) {
    gloss = max(B.z * 2. - 1., 0.);
    light = max(1. - B.z * 2., 0.);
    vec2 drift = vec2(uT * .0035, 0.);
    vec3 l3 = uM0 * L.x + uM1 * L.y + uM2 * L.z;
    float cl = texture(uClouds, spot(u + drift, l0) / vec2(SHEET.x, BASE.y)).r;
    float sh = texture(uClouds, spot(flat2(normalize(s + .03 * l3)) + drift, l0) / vec2(SHEET.x, BASE.y)).r;
    c *= 1. - .5 * sh * (1. - cl);
    c = mix(c, vec3(.98), cl * .88);
    gloss *= 1. - cl;
    light *= 1. - cl * .8;
  }
  float dusk = dot(n, L) * 6.5 - .35;
  vec3 o = c * (.045 + 1.55 * k) * uLc * uDim + c * vec3(1., .42, .22) * exp(-dusk * dusk) * .08 * uDim;
  float sp = max(reflect(-L, nb).z, 0.);
  o += uLc * (pow(sp, 70.) * 1.5 + pow(sp, 12.) * .16) * gloss * uDim;
  if (sea) {
    o += vec3(1., .72, .36) * light * night * 1.5;
  } else if (uKind > 2.5 && uKind < 3.5) {
    float pu = .72 + .38 * sin(uT * .9 + s.x * 7. + s.y * 11.) * sin(uT * .37 + s.z * 9.);
    o += mix(vec3(1., .20, .03), vec3(1., .78, .30), light * light) * light * light * 2.1 * pu;
  } else if (uKind > 3.5 && uKind < 4.5) {
    float la = abs(s.y), cu = vn(vec3(ca * 5., sa * 5., uT * .45)), cv = vn(vec3(ca * 16., sa * 16., uT * .9));
    float w = (la - .80 - .05 * cu) * 17.;
    o += mix(vec3(.10, 1., .62), vec3(.55, .35, 1.), smoothstep(.76, .92, la)) * exp(-w * w) * (.25 + cv) * (.55 + .75 * night);
  } else if (uKind > 4.5 && uKind < 5.5) {
    float pu = .6 + .5 * sin(uT * 1.6 - s.y * 9. + s.x * 4.);
    o += mix(uCol, vec3(.75, 1., 1.), .25) * light * (.35 + .9 * pu);
  }
  // the air at its edge
  float f = 1. - n.z, back = max(-S.z, 0.);
  f = f * f * f;
  vec3 air = mix(uCol, vec3(.85, .94, 1.), .30);
  o += air * f * (.10 + 1.15 * smoothstep(-.45, .7, dot(n, normalize(S + vec3(0., 0., uFill * .5))))) * uLc * uDim;
  o += air * f * f * back * back * 1.8 * smoothstep(-.9, .2, day) * uLc + uCol * uFlash * .9;
  o += air * smoothstep(1. - 3. * uAa, 1., d) * (.10 + .45 * smoothstep(-.4, .6, day)) * uLc;
  fragColor = vec4(tone(o) * al, al);
}
