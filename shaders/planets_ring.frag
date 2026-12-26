#version 460 core
precision highp float;
#include <flutter/runtime_effect.glsl>
#include "planets_noise.glsl"
uniform vec2 uC;
uniform float uR;
uniform float uAa;
uniform float uNear;  // radius over distance: how strongly the near side grows
uniform vec3 uA;      // the ring's two directions, seen from here
uniform vec3 uB;
uniform vec3 uSun;    // in radii
uniform vec3 uCol;
uniform vec3 uLc;
uniform float uUsed;
uniform float uDim;
uniform float uShow;
uniform float uT;
uniform float uFine;  // 0 when it is too small on screen for grains
out vec4 fragColor;
// A ring is a budget: the bright part is used up. Drawn right after its
// planet, which hides the far half.
void main() {
  vec2 q = (FlutterFragCoord().xy - uC) / uR;
  q.y = -q.y;
  // which point of the ring's plane this pixel looks at
  vec2 a = uA.xy + q * uNear * uA.z, b = uB.xy + q * uNear * uB.z;
  float det = a.x * b.y - a.y * b.x, side = det < 0. ? -1. : 1., flatness = abs(det);
  vec2 p = vec2(q.x * b.y - q.y * b.x, a.x * q.y - a.y * q.x) * side / max(flatness, .012);
  float d = length(p), w = uAa / max(flatness, .05);
  float al = smoothstep(1.36 - w, 1.41 + w, d) * (1. - smoothstep(1.98 - w, 2.03 + w, d)) * smoothstep(.012, .05, flatness);
  vec3 v = uA * p.x + uB * p.y;
  al *= v.z < 0. ? smoothstep(1. - uAa, 1. + uAa, length(q)) : 1.;
  float an = atan(p.y, p.x), ang = fract(an / 6.28318 + .75);
  float bands = .30 + .55 * vn(vec3(d * 24., 1., 3.)) + .45 * mix(.5, vn(vec3(d * 75., 7., 1.)), uFine) * smoothstep(1.4, 1.6, d);
  bands *= 1. - .92 * (1. - smoothstep(0., .018 + w, abs(d - 1.76))) * .018 / (.018 + w);
  bands *= 1. - .5 * (1. - smoothstep(0., .01 + w, abs(d - 1.55))) * .01 / (.01 + w);
  float gr = an - uT * .25 / max(d, .5), sp = mix(.5, vn(vec3(d * 110., cos(gr) * 60., sin(gr) * 60.)), uFine);
  bands *= .78 + .45 * sp;
  float full = min(uUsed, 1.), soft = .004 + uAa * .15;
  float on = 1. - smoothstep(-soft, soft, ang - full), tip = exp(-abs(ang - full) * 90.) * step(uUsed, 1.);
  vec3 c = uUsed > 1. ? vec3(1., .27, .22) : mix(uCol, vec3(1.), .35);
  vec3 L = normalize(uSun - v);
  float al2 = dot(v, L), sh = al2 < 0. ? smoothstep(.90, 1.06, length(v - L * al2)) : 1.;
  float back = max(-L.z, 0.);
  float k = (mix(.12, .95, on) * bands * (1. + back * back * back * .9) + tip * .8) * al * mix(.10, 1., sh) * uShow;
  vec3 o = clamp(c * uLc * k * uDim, 0., 1.);
  fragColor = vec4(o, max(min(k * .9, .95), max(o.r, max(o.g, o.b))));
}
