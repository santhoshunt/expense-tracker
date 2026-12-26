#version 460 core
precision highp float;
#include <flutter/runtime_effect.glsl>
#include "planets_noise.glsl"
#include "planets_deep.glsl"
uniform vec2 uSize;
out vec4 fragColor;
// Deep space, painted once: a milky way with dust lanes, coloured gas and two
// far galaxies. The first and last columns are the same place, so the sky
// shader reads across the join without a line.
vec3 galaxy(vec3 d, vec3 at, float size, vec3 a, vec3 b, float tilt) {
  vec3 o = vec3(0.);
  if (dot(d, at) > .9) {
    vec3 x = normalize(cross(at, vec3(.2, 1., .1))), y = cross(at, x);
    vec2 u = vec2(dot(d, x), dot(d, y) / tilt) / size;
    float r = length(u);
    if (r < 1.) {
      float arm = .5 + .5 * cos(2. * atan(u.y, u.x) - 6.5 * log(r + .06));
      float n = fb6(vec3(u * 6., 2.));
      o = (b * exp(-r * 11.) * 1.8 + a * arm * arm * exp(-r * 3.4) * (.35 + n)) * (1. - smoothstep(.55, 1., r));
    }
  }
  return o;
}
void main() {
  vec3 d = globe((FlutterFragCoord().xy - .5) / (uSize - 1.));
  float h = dot(d, normalize(vec3(.42, .80, -.42))), w = fb6(d * 2.4 + vec3(4.));
  float b0 = (h + (w - .5) * .22) * 3.3, band = exp(-b0 * b0);
  float core = pow(max(dot(d, normalize(vec3(-.72, .62, .46))), 0.), 5.);
  float dust = fb6(d * 5.5 + w * 2.4), l0 = (h + (w - .5) * .3) * 9.;
  float lane = smoothstep(.42, .62, dust) * exp(-l0 * l0);
  vec3 c = vec3(.010, .013, .028) + band * (.35 + .9 * dust) * mix(vec3(.055, .070, .135), vec3(.21, .135, .10), core) * (1. + 1.4 * core);
  c *= 1. - .78 * lane;
  float a = fb6(d * 1.7 + vec3(9., 2., 5.) + w), b = fb6(d * 3.1 - vec3(a * 2.6)), e = fb6(d * 6.3 + b * 3.);
  c += vec3(.02, .13, .20) * smoothstep(.50, .82, a * .55 + b * .5) * (.4 + e) * 1.25;
  c += vec3(.24, .05, .17) * pow(smoothstep(.52, .86, b * .75 + e * .28), 1.4) * 1.15;
  c += vec3(.32, .14, .05) * pow(smoothstep(.60, .90, 1. - abs(2. * b - 1.)), 4.) * smoothstep(.45, .7, a) * .35;
  c += galaxy(d, normalize(vec3(.35, -.62, -.70)), .115, vec3(.30, .42, .80), vec3(1., .86, .66), .42);
  c += galaxy(d, normalize(vec3(-.80, -.30, .52)), .06, vec3(.55, .35, .62), vec3(1., .8, .7), .8);
  fragColor = vec4(sqrt(clamp(c, 0., 1.)), 1.);
}
