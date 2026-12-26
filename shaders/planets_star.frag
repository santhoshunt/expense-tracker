#version 460 core
precision highp float;
#include <flutter/runtime_effect.glsl>
#include "planets_noise.glsl"
uniform vec2 uC;
uniform float uR;
uniform float uAa;
uniform float uT;
uniform float uHot;
uniform vec3 uCol;
out vec4 fragColor;
// The star's body: a dark glass ball with light moving inside it.
void main() {
  vec2 q = (FlutterFragCoord().xy - uC) / uR;
  q.y = -q.y;
  float d = min(length(q), 1.), al = 1. - smoothstep(1. - 1.5 * uAa, 1., length(q));
  vec3 n = vec3(q, sqrt(max(1. - d * d, 0.)));
  float w = fbm(n * 2.1 + vec3(0., uT * .05, uT * .09)), g = fbm(n * 3.4 + w * 2.2 + vec3(0., 0., uT * .13));
  float v = smoothstep(.42, .72, g), ve = pow(1. - abs(2. * fbm(n * 4.6 + vec3(w * 3., uT * .10, 0.)) - 1.), 9.), f = 1. - n.z;
  vec3 c = uCol * vec3(.55, .75, 1.) * (.035 + .11 * v) + uCol * vec3(.75, .95, 1.15) * ve * ve * (.10 + .75 * v);
  c += uCol * f * f * .70 + uHot * (uCol * .9 + .35) * (.35 + v);
  fragColor = vec4(tone(c) * al, al);
}
