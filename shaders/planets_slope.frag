#version 460 core
precision highp float;
#include <flutter/runtime_effect.glsl>
uniform vec2 uSize;
uniform float uAmp;
uniform sampler2D uHeights;
out vec4 fragColor;
// Hills and valleys from the painted heights: how steep the ground is to the
// east and to the south, squeezed into 0 to 1, with the light passed through.
vec3 at(vec2 p) {
  p.x = mod(p.x + uSize.x, uSize.x);
  p.y = clamp(p.y, 0., uSize.y - 1.);
  return texture(uHeights, (p + .5) / uSize).rgb;
}
float high(vec2 p) {
  vec3 v = at(p);
  return (v.x + v.y / 255.) * 3.;
}
void main() {
  vec2 p = floor(FlutterFragCoord().xy);
  float sb = max(sin((p.y + .5) / uSize.y * 3.1415927), .05);
  float x = (high(p + vec2(1., 0.)) - high(p - vec2(1., 0.))) / (2. * 6.2831853 / uSize.x * sb);
  float y = (high(p + vec2(0., 1.)) - high(p - vec2(0., 1.))) / (2. * 3.1415927 / uSize.y);
  vec2 v = vec2(x, y) * uAmp;
  fragColor = vec4(v / (1. + abs(v)) * .5 + .5, at(p).z, 1.);
}
