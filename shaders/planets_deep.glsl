// Finer noise, only used while painting the pictures.
float fb6(vec3 p) {
  float a = .5, s = 0.;
  for (int i = 0; i < 6; i++) {
    s += a * vn(p);
    p = p * 2.07 + vec3(3.1, 1.7, 7.3);
    a *= .5;
  }
  return s;
}
vec3 h33(vec3 i) { return vec3(h3(i + 3.7), h3(i + 11.3), h3(i + 23.9)); }
// The direction a pixel of a globe laid flat stands for.
vec3 globe(vec2 u) {
  float a = (u.x - .5) * 6.2831853, b = u.y * 3.1415927;
  return vec3(cos(a) * sin(b), cos(b), sin(a) * sin(b));
}
