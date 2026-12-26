#version 460 core
precision highp float;
#include <flutter/runtime_effect.glsl>
#include "planets_noise.glsl"
#include "planets_deep.glsl"
uniform vec2 uSize;
out vec4 fragColor;
void main() {
  vec3 d = globe(FlutterFragCoord().xy / uSize);
  float cl = fb6(d * 2.6 + fbm(d * 3. + 7.) * 1.6), sw = fbm(d * vec3(3., 9., 3.) + cl * 2.);
  fragColor = vec4(vec3(smoothstep(.50, .72, cl * .8 + sw * .24)), 1.);
}
