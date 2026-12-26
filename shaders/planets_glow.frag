#version 460 core
precision highp float;
#include <flutter/runtime_effect.glsl>
#include "planets_noise.glsl"
uniform vec2 uC;
uniform float uR;
uniform float uEx;    // how far it reaches, in radii
uniform float uAa;    // one screen pixel, in radii
uniform float uKind;  // 0 a planet's air, 1 the star's rim and rays, 2 a lens flare, 3 the burst's cloud, 4 its shock ring, 5 a comet's tail, 6 a soft ball of light
uniform float uPow;
uniform float uT;
uniform vec2 uDir;    // towards the star; for a tail, to its end
uniform vec3 uCol;
uniform vec2 uBend;   // how far a tail has curved away by its end
out vec4 fragColor;
// Only ever added to what is already there. Every edge is one pixel soft, so
// nothing blinks when rounding moves it.
void main() {
  vec2 q = (FlutterFragCoord().xy - uC) / uR;
  q.y = -q.y;
  float d = length(q), a = 0., edge = 1. - smoothstep(uEx * .55, uEx, d), over = max(d, 1.) - 1.;
  float inside = 1. - smoothstep(1. - uAa, 1. + uAa, d);
  vec2 n = q / max(d, .001);
  vec3 c = uCol;
  if (uKind < .5) {
    a = exp(-over * 7.5) * smoothstep(.97 - uAa, .97 + uAa, d) * (.62 + .5 * exp(-abs(d - 1.) * 40.)) * (.22 + .78 * smoothstep(-.7, 1., dot(n, uDir)));
  } else if (uKind < 1.5) {
    float ray = fbm(vec3(n * 2.4, uT * .16)) * .75 + fbm(vec3(n * 6., uT * .25 + 4.)) * .45;
    a = exp(-over * mix(3.4, 1.05, smoothstep(.35, .95, ray))) * .78 * smoothstep(.985 - uAa, .985 + uAa, d);
    a += (smoothstep(.62, 1., d) * pow(min(d, 1.), 7.) * .95 + .05) * inside;
    a += exp(-abs(d - 1.) * 26.) * .55;
  } else if (uKind < 2.5) {
    a = exp(-abs(q.y) * 46.) * exp(-abs(q.x) * 2.1) * .85 + exp(-d * 7.) * .35;
    edge = 1. - smoothstep(uEx * .3, uEx, abs(q.x));
    c = mix(uCol, vec3(1.), exp(-abs(q.x) * 7.) * .6);
  } else if (uKind < 3.5) {
    float f = fbm(vec3(n * 2.6, d * 1.8 - uT * .12) + 3.), g = fbm(vec3(q * 4.4, uT * .07));
    float v = 1. - abs(2. * fbm(vec3(q * 3.1 + f, uT * .05 + 2.)) - 1.);
    v = v * v * v * v * v;
    a = smoothstep(.15, .82, d) * (1. - smoothstep(.80, 1., d + (f - .5) * .34)) * (.10 + g * .5) + v * (1. - smoothstep(.55, 1.02, d)) * .75;
    edge = 1.;
    c = mix(mix(vec3(.20, .55, 1.), vec3(1., .30, .42), smoothstep(.25, .75, f + d * .2 - .1)), vec3(1., .74, .38), v * .7);
  } else if (uKind < 4.5) {
    a = exp(-abs(d - 1.) * mix(60., 30., inside)) + .10 * smoothstep(.4, 1., d) * inside;
    edge = 1. - smoothstep(uEx * .9, uEx, d);
  } else if (uKind < 5.5) {
    float l2 = max(dot(uDir, uDir), .01), s = clamp(dot(q, uDir) / l2, 0., 1.);
    s = clamp(dot(q - uBend * s * s, uDir) / l2, 0., 1.);
    vec2 v = q - uDir * s - uBend * s * s;
    float w = .075 + .20 * s;
    a = exp(-dot(v, v) / (w * w) * 1.5) * pow(1. - s, 1.1);
    edge = 1.;
  } else {
    a = 1. - smoothstep(.15, 1., d);
    edge = 1.;
  }
  vec3 o = c * a * edge * uPow;
  // large faint light would show its steps
  if (uKind > 4.5) o += (h3(vec3(FlutterFragCoord().xy, 1.)) - .5) / 200. * smoothstep(0., .02, a);
  o = clamp(o, 0., 1.);
  fragColor = vec4(o, max(o.r, max(o.g, o.b)));
}
