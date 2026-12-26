// One kind of world, painted once. The file that includes this sets K:
// 0 striped gas giant with a storm, 1 craters, 2 ocean with city lights,
// 3 lava, 4 marble, 5 glowing cracks, 6 ice.
// Pictures cannot carry data in alpha (Flutter multiplies colour by it), so a
// world is two opaque pictures: colour, and shape.
#include <flutter/runtime_effect.glsl>
#include "planets_noise.glsl"
#include "planets_deep.glsl"
uniform vec2 uSize;
uniform vec3 uCol;
uniform float uSeed;
uniform float uShape;
out vec4 fragColor;

#if K == 0
const vec3 EYE = vec3(.7682, -.3585, .5305);
float eyeAt(vec3 s) { return acos(clamp(dot(s, EYE), -1., 1.)); }
vec3 gasAt(vec3 s) {
  float d = eyeAt(s), a = 3.4 * exp(-d * d * 30.);
  return s * cos(a) + cross(EYE, s) * sin(a) + EYE * dot(EYE, s) * (1. - cos(a));
}
#endif
#if K == 5
vec2 cells(vec3 p) {
  vec3 i = floor(p), f = p - i;
  float a = 9., b = 9.;
  for (int x = -1; x < 2; x++) {
    for (int y = -1; y < 2; y++) {
      for (int z = -1; z < 2; z++) {
        vec3 g = vec3(float(x), float(y), float(z));
        float d = length(g + h33(i + g) - f);
        b = min(b, max(a, d));
        a = min(a, d);
      }
    }
  }
  return vec2(a, b);
}
#endif
#if K == 1
float pits(vec3 p) {
  vec3 i = floor(p), f = p - i;
  float h = 0.;
  for (int x = -1; x < 2; x++) {
    for (int y = -1; y < 2; y++) {
      for (int z = -1; z < 2; z++) {
        vec3 g = vec3(float(x), float(y), float(z)), r = h33(i + g);
        float R = .16 + .42 * r.z * r.z, d = length(g + r - f) / R;
        h += min(d * d - 1., 0.) * .55 * R + exp(-(d - 1.) * (d - 1.) * 22.) * .32 * R;
      }
    }
  }
  return h;
}
#endif

float height(vec3 s) {
#if K == 0
  s = gasAt(s);
  return .16 * fb6(s * vec3(3., 13., 3.) + fbm(s * vec3(2., 5., 2.) + uSeed) * 2.5);
#elif K == 1
  return pits(s * 2.3 + uSeed) * 1.1 + pits(s * 5.6 + uSeed) * .5 + pits(s * 13.) * .22 + fb6(s * 6. + uSeed) * .16;
#elif K == 2
  return max(fb6(s * 1.9 + uSeed + .6 * fbm(s * 4. + uSeed)), .515) * 1.1;
#elif K == 3
  float r = 1. - abs(2. * fbm(s * 2.7 + uSeed + .5 * fbm(s * 5.)) - 1.);
  return fb6(s * 5. + uSeed) * .55 - smoothstep(.80, .97, r) * .30;
#elif K == 4
  return .10 * fb6(s * 3. + fbm(s * 3. + uSeed) * 3.);
#elif K == 5
  vec2 c = cells(s * 4.2 + uSeed);
  return smoothstep(.0, .16, c.y - c.x) * .20 + fb6(s * 9.) * .10;
#else
  float h = fb6(s * 4. + uSeed) * .22;
  for (int i = 0; i < 9; i++) {
    vec3 n = normalize(h33(vec3(float(i) * 3.1 + uSeed)) - .5);
    float d = abs(dot(s, n) - (h3(vec3(float(i), 2., uSeed)) - .5) * .9 + (fbm(s * 3. + float(i)) - .5) * .16);
    h -= exp(-d * 70.) * .10 - exp(-abs(d - .03) * 70.) * .05;
  }
  return h;
#endif
}

// xyz is the ground's colour. w is its own light, or for the ocean one number
// for two things that never share a place: above a half the sea's shine, below
// it the city lights.
vec4 ground(vec3 s, float h) {
  vec3 col = uCol, deep = col * .34, lite = mix(col, vec3(1.), .55), c = col;
  float e = 0.;
#if K == 0
  vec3 z = gasAt(s);
  float w = fbm(z * vec3(2., 5., 2.) + uSeed), lat = z.y + (w - .5) * .16;
  float b = fbm(vec3(lat * 9., uSeed, w * .7)), t = fb6(z * vec3(3., 15., 3.) + w * 3.);
  c = mix(deep, col, smoothstep(.28, .5, b));
  c = mix(c, lite, smoothstep(.47, .68, b * .7 + t * .32));
  c = mix(c, vec3(1., .95, .88), smoothstep(.60, .74, t) * .35);
  float d = eyeAt(s), rim = (d - .27) * 13.;
  c = mix(c, mix(col.brg, vec3(1., .78, .6), .5) * (.65 + .5 * t), exp(-d * d * 26.) * .8);
  c *= 1. - .35 * exp(-rim * rim);
#elif K == 1
  float n = fb6(s * 3. + uSeed), m = fbm(s * 1.6 + uSeed * 2.);
  c = mix(deep * 1.1, mix(col, vec3(.9), .18), n * .8 + .18);
  c = mix(c, deep, smoothstep(.52, .66, m) * .55);
  c += vec3(.22) * smoothstep(.05, .22, h);
#elif K == 2
  float x = fb6(s * 1.9 + uSeed + .6 * fbm(s * 4. + uSeed)), land = smoothstep(.508, .522, x);
  vec3 sea = mix(col * .10, mix(col, vec3(.1, .9, .95), .35) * .62, smoothstep(.40, .515, x));
  vec3 dirt = mix(mix(col, vec3(.36, .52, .22), .55), mix(col, vec3(.86, .74, .52), .55), smoothstep(.53, .64, x + .10 * (fbm(s * 9.) - .5)));
  dirt = mix(dirt, vec3(.95), smoothstep(.68, .74, x));
  c = mix(sea, dirt, land);
  float ice = smoothstep(.80, .86, abs(s.y) + .12 * (fbm(s * 7.) - .5));
  c = mix(c, vec3(.93, .97, 1.), ice);
  float town = smoothstep(.46, .62, fbm(s * 5. + uSeed * 3.)) * land * (1. - ice);
  float lights = town * (smoothstep(.72, .95, vn(s * 58.)) + smoothstep(.62, .9, vn(s * 120.)) * .7 + .05);
  e = .5 + .5 * (1. - land) * (1. - ice) - .5 * clamp(lights, 0., 1.);
#elif K == 3
  float r = 1. - abs(2. * fbm(s * 2.7 + uSeed + .5 * fbm(s * 5.)) - 1.), n = fb6(s * 7. + uSeed);
  c = mix(vec3(.05, .035, .04), mix(col * .42, vec3(.22, .13, .12), .45), n * 1.1);
  e = smoothstep(.905, .985, r) + .30 * smoothstep(.72, .96, r) * n;
#elif K == 4
  float a = fbm(s * 2. + uSeed), b = fb6(s * 3. + a * 3.5), d = fbm(s * vec3(2., 7., 2.) + b * 2.);
  c = mix(mix(col * .45, vec3(.62, .20, .55) * .7, .35), col, smoothstep(.3, .6, b));
  c = mix(c, vec3(1., .93, .95), smoothstep(.50, .72, d) * .75);
#elif K == 5
  vec2 k = cells(s * 4.2 + uSeed), m = cells(s * 11. + uSeed);
  float line = 1. - smoothstep(.0, .05, k.y - k.x), fine = 1. - smoothstep(.0, .06, m.y - m.x);
  float on = smoothstep(.42, .6, fbm(s * 2.6 + uSeed));
  c = mix(vec3(.03, .06, .08), col * .34, fb6(s * 6.) * 1.1);
  e = line + fine * on * .55 + on * smoothstep(.75, .95, vn(s * 70.)) * .6;
#else
  float n = fb6(s * 4. + uSeed);
  c = mix(mix(col, vec3(1.), .62), vec3(.97, .98, 1.), n);
  c = mix(c, mix(col * .42, vec3(.40, .22, .55), .4), (1. - smoothstep(-.07, .02, h - .12)) * .85);
#endif
  return clamp(vec4(c, e), 0., 1.);
}

void main() {
  vec3 s = globe(FlutterFragCoord().xy / uSize);
  float h = height(s);
  vec4 g = ground(s, h);
  float z = clamp((h + 1.5) / 3., 0., 1.) * 255.;
  fragColor = uShape > .5 ? vec4(floor(z) / 255., fract(z), g.w, 1.) : vec4(g.rgb, 1.);
}
