#version 460 core
precision highp float;
#include <flutter/runtime_effect.glsl>
#include "planets_noise.glsl"
uniform vec2 uC;
uniform float uR;      // the hole's own radius on screen
uniform float uT;
uniform float uOn;
uniform float uSteps;  // how finely light is followed: 64 at best
uniform vec3 uN;       // the disk's axis and one direction in it, seen from here
uniform vec3 uU;
out vec4 fragColor;
// A black hole: every ray of light is bent on its way past, so the far side of
// the glowing disk shows above and below it.
vec4 disk(vec3 c, float r, vec3 v) {
  vec3 W = cross(uN, uU);
  float a = atan(dot(c, W), dot(c, uU)), sp = 2.6 / pow(r, 1.5), x = fract(uT * .11), b = 0.;
  for (int i = 0; i < 2; i++) {
    float ph = fract(x + float(i) * .5), w = 1. - abs(2. * ph - 1.), an = a - sp * (ph - .5) * 9. - float(i) * 2.1;
    b += w * (fbm(vec3(r * 2.6, cos(an) * 2.2, sin(an) * 2.2)) * .75 + fbm(vec3(r * 7.5, cos(an) * 4.5 + 3., sin(an) * 4.5)) * .5);
  }
  b = .10 + .92 * b;
  float body = smoothstep(2.35, 2.95, r) * (1. - smoothstep(4.6, 6.6, r)), heat = pow(2.6 / r, 1.1);
  float near = 1. / (1. + .42 * dot(cross(uN, c) / r, v));
  vec3 k = mix(vec3(.75, .13, .04), vec3(1., .50, .17), smoothstep(.35, .75, heat));
  k = mix(k, vec3(1., .90, .74), smoothstep(.72, 1.05, heat));
  float l = body * pow(b, 1.8) * 1.9;
  return vec4(k * l * (.70 + 2.1 * heat * heat) * near * near * near, clamp(l * .95, 0., .96));
}
void main() {
  vec2 q = (FlutterFragCoord().xy - uC) / uR;
  q.y = -q.y;
  vec3 c = vec3(0.);
  float T = 1., hit = 0.;
  if (dot(q, q) < 49.) {
    vec3 p = vec3(q, 11.), v = vec3(0., 0., -1.), h = cross(p, v);
    float h2 = dot(h, h), coarse = 64. / uSteps;
    for (int i = 0; i < 64; i++) {
      float r = length(p);
      if (r < 1.02) {
        hit = 1.;
        break;
      }
      if (T < .03 || float(i) >= uSteps || (r > 6.8 && dot(p, v) > 0.)) break;
      float dt = clamp((r - .8) * .20 * coarse, .045 * coarse, 1.2 * coarse), r2 = r * r;
      v = normalize(v - 1.5 * h2 * p / (r2 * r2 * r) * dt);
      vec3 w = p + v * dt;
      float a = dot(p, uN), b = dot(w, uN);
      if (a * b < 0.) {
        vec3 x = mix(p, w, a / (a - b));
        float rr = length(x);
        if (rr > 2.3 && rr < 6.7) {
          vec4 e = disk(x, rr, v);
          c += e.rgb * T;
          T *= 1. - e.a;
        }
      }
      p = w;
    }
  }
  vec3 o = tone(c * uOn * 1.1);
  float al = (hit > .5 ? 1. : 1. - T) * uOn;
  fragColor = vec4(o, max(al, max(o.r, max(o.g, o.b))));
}
