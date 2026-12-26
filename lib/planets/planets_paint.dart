import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import 'planets_art.dart';
import 'planets_pace.dart';
import 'planets_scene.dart';

/// Draws a [PlanetsScene].
///
/// Flutter shaders cannot say how deep a pixel is, so everything is drawn from
/// far to near. Two things never share a depth: what belongs together is drawn
/// in one fixed order (the burst's cloud behind everything; a planet's ball,
/// its ring, its air; the star's body or the black hole; the star's light over
/// all of them), and equal distances are settled by a fixed number.
class ScenePainter {
  ScenePainter(this.scene, this.art);
  final PlanetsScene scene;
  final PlanetArt art;
  PlanetsQuality quality = PlanetsQuality.full;

  // One of each is enough: Flutter copies the numbers at every draw.
  late final _ball = art.shader('ball'),
      _sky = art.shader('sky'),
      _rock = art.shader('rock');
  late final _glow = art.shader('glow'),
      _star = art.shader('star'),
      _ring = art.shader('ring'),
      _hole = art.shader('hole');

  double _dpr = 1;
  ui.Image? _small;
  int dotCount = 0;

  /// How many programs have been drawn on the screen itself, one a frame, so
  /// that none is met for the first time in the middle of a movement.
  int warmed = 0;

  /// How many objects of each small category and bill the last frame drew
  /// inside the screen, for tests.
  final drawn = <String, int>{};

  /// The pictures may have been painted again since the last frame.
  int _painted = -1;
  void _takePictures() {
    if (_painted == art.version) return;
    _painted = art.version;
    _ball.setImageSampler(1, art.clouds, filterQuality: FilterQuality.low);
    _sky.setImageSampler(0, art.sky, filterQuality: FilterQuality.low);
    _rock.setImageSampler(
      0,
      art.world(WorldLook.moon)!,
      filterQuality: FilterQuality.low,
    );
  }

  void dispose() {
    _small?.dispose();
    for (final s in [_ball, _sky, _rock, _glow, _star, _ring, _hole]) {
      s.dispose();
    }
  }

  void paint(Canvas canvas, Size size, double dpr) {
    if (size.isEmpty) return;
    scene.fit(size.width, size.height);
    // under the sky, so that nobody sees it
    if (warmed < PlanetArt.drawing) art.warm(canvas, warmed++);
    if (quality.scale >= 1) {
      _dpr = dpr;
      _paint(canvas, size);
      return;
    }
    final img = picture(size, dpr * quality.scale);
    _small?.dispose();
    _small = img;
    canvas.drawImageRect(
      img,
      Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
      Offset.zero & size,
      Paint()..filterQuality = FilterQuality.low,
    );
  }

  /// The scene as it is now, as a picture.
  ui.Image picture(Size size, double dpr) {
    scene.fit(size.width, size.height);
    final w = (size.width * dpr).ceil(),
        h = (size.height * dpr).ceil(),
        r = ui.PictureRecorder();
    _dpr = dpr;
    _paint(Canvas(r)..scale(w / size.width, h / size.height), size);
    final pic = r.endRecording(), img = pic.toImageSync(w, h);
    pic.dispose();
    return img;
  }

  // ---- one frame ----

  double _dim = 1;
  List<double> _lc = const [1, 1, 1], _starColor = const [.42, .56, 1];
  final _things = <_Thing>[], _discs = <_Disc>[], _hot = <String, double>{};

  void _paint(Canvas canvas, Size size) {
    final s = scene,
        t = s.time,
        age = s.age,
        k = s.lens,
        box = Offset.zero & size;
    _takePictures();
    drawn.clear();
    canvas.save();
    canvas.clipRect(box);
    _dim = s.ember ? .95 : (age >= 0 ? 1 + age * .5 : 1);
    _lc = s.ember
        ? const [1.22, .70, .44]
        : (age >= 0 ? const [1.1, .9, .9] : const [.95, .99, 1.10]);
    final a1 = age.clamp(0.0, 1.0);
    _starColor = s.ember
        ? const [1, .30, .16]
        : [mix(.42, 1, a1), mix(.56, .34, a1), mix(1, .25, a1)];

    // money leaving the star makes it flare, and its category when it lands
    var kick = 0.0;
    _hot.clear();
    for (final f in s.flights) {
      final e = t - f.since;
      kick = math.max(kick, .7 - e);
      if (e > 1.15) _hot[f.id] = math.max(0, 2.15 - e);
    }

    final middle = s.project(V3.zero),
        lens = 342 * s.scale,
        warm = s.blown ? 1.0 : (s.ember ? s.hole : 0.0);
    setFloats(_sky, [
      s.cx, s.cy, lens, ..._v(s.rt), ..._v(s.up), ..._v(s.fw), //
      mix(1, 1.9, warm), mix(1, .78, warm), mix(1, .66, warm),
      (middle.$1 - s.cx) / lens,
      (s.cy - middle.$2) / lens,
      middle.$3 > .2 ? s.hole * holeSize * 3.3 * k / lens / middle.$3 : 0,
      t % 3600,
      s.flash * .9 + s.arrival,
      s.rush,
      quality.starLayers.toDouble(),
      PlanetArt.skySize.width,
      PlanetArt.skySize.height,
    ]);
    canvas.drawRect(box, Paint()..shader = _sky);

    _things.clear();
    _discs.clear();
    for (final p in s.planets) {
      final at = s.project(p.at), px = p.r * k / at.$3;
      if (at.$3 <= .05 || px < .3) continue;
      _things.add(_Thing(at, px, p.slot, planet: p));
      _discs.add(_Disc(at.$1, at.$2, px, at.$3));
    }
    for (final m in s.moons) {
      final at = s.project(m.at), px = m.r * k / at.$3;
      if (at.$3 <= .05 || px < .3) continue;
      _things.add(_Thing(at, px, 20 + m.nth, moon: m));
      _discs.add(_Disc(at.$1, at.$2, px, at.$3));
    }
    if (!s.below) {
      for (final c in s.comets) {
        final at = s.project(c.at),
            px =
                c.r *
                s.intro *
                mix(1 - s.close, 1, math.min(1, c.near * 3)) *
                k /
                at.$3;
        if (at.$3 <= .05 || px < .1) continue;
        _things.add(_Thing(at, px, 30 + c.nth, comet: c));
        // its near side hides what flies inside it as well
        if (c.near > .02) {
          _discs.add(_Disc(at.$1, at.$2, px * .84, at.$3 - c.r * .75));
        }
      }
    }
    if (middle.$3 > .05) {
      _things.add(_Thing(middle, 0, 40));
      final body = s.ember ? holeShadow * s.hole : s.starR * .985;
      if (body > 0) {
        _discs.add(
          _Disc(
            middle.$1,
            middle.$2,
            body * k / middle.$3,
            middle.$3,
            star: true,
          ),
        );
      }
    }
    _things.sort((a, b) {
      final c = b.at.$3.compareTo(a.at.$3);
      return c != 0 ? c : a.order - b.order;
    });
    _sortRocks();
    _drawBurst(canvas, middle);
    for (var i = 0; i <= _things.length; i++) {
      _drawRocks(canvas, i);
      if (i == _things.length) break;
      final o = _things[i];
      if (o.planet != null) {
        _drawPlanet(canvas, o, o.planet!);
      } else if (o.moon != null) {
        _drawBall(
          canvas,
          o.at,
          o.px,
          o.moon!.at,
          o.moon!.r,
          WorldLook.moon,
          const [.30, .31, .36],
          o.order % 20 * 1.9,
          0,
          .35,
        );
      } else if (o.comet != null) {
        _drawComet(canvas, o, o.comet!);
      } else {
        _drawStar(canvas, o.at, math.max(0, kick));
      }
    }
    if (middle.$3 > .05) _drawStarLight(canvas, middle, math.max(0, kick));
    _drawDots(canvas);
    canvas.restore();
  }

  static List<double> _v(V3 v) => [v.x, v.y, v.z];

  // ---- the star, its burst, the black hole ----

  /// What the burst throws off, behind everything.
  void _drawBurst(Canvas canvas, (double, double, double) at) {
    final s = scene, since = s.since, k = s.lens / at.$3;
    if (s.blown && s.gone > .02 && since < 10 && at.$3 > .05) {
      _drawGlow(
        canvas,
        at,
        (.9 + 4.6 * (1 - math.exp(-since * .55))) * k,
        1.12,
        3,
        s.gone *
            .85 *
            math.exp(-since * .24) *
            ease(since / .5) *
            (1 - ease((since - 7) / 3)),
        const [1, 1, 1],
      );
      if (since < 1.5) {
        _drawGlow(
          canvas,
          at,
          (.3 + since * 6.5) * k,
          1.25,
          4,
          1.1 * math.pow(1 - since / 1.5, 2),
          const [.75, .86, 1],
        );
      }
    }
  }

  void _drawStar(Canvas canvas, (double, double, double) at, double kick) {
    final s = scene,
        t = s.time,
        k = s.lens / at.$3,
        age = s.age,
        o = Offset(at.$1, at.$2);
    if (s.hole > .01) {
      final n = s.view(diskN), u = s.view(diskU), px = holeSize * k;
      setFloats(_hole, [
        at.$1,
        at.$2,
        px,
        t % 3600,
        s.hole,
        quality.holeSteps.toDouble(),
        ..._v(n),
        ..._v(u),
      ]);
      canvas.drawCircle(o, px * 7, Paint()..shader = _hole);
    }
    if (s.starR > .01 && !s.ember) {
      final px = s.starR * k, body = px * .985;
      setFloats(_star, [
        at.$1,
        at.$2,
        body,
        1 / (body * _dpr),
        t % 3600,
        (age >= 0 ? .25 + age * .9 : 0) + kick * .4,
        ..._starColor,
      ]);
      canvas.drawCircle(o, body, Paint()..shader = _star);
    }
  }

  /// The star's flare and rim. They reach past the inner orbits, so they are
  /// not in front of or behind a planet as a whole: they fall on every part of
  /// a ball that is farther away than the star, and on no part that is nearer.
  /// That way nothing jumps when a planet passes the star's distance.
  void _drawStarLight(Canvas canvas, (double, double, double) at, double kick) {
    final s = scene,
        t = s.time,
        k = s.lens / at.$3,
        age = s.age,
        since = s.since,
        px = s.starR * k,
        star = s.starR > .01 && !s.ember;
    if (!star && s.flash <= .01) return;
    final all = Rect.fromCircle(center: Offset(at.$1, at.$2), radius: 9000),
        reach = s.flash > .01 ? 9000.0 : math.max(px * 3.4, 6.2 * k);
    canvas.save();
    for (final o in _things) {
      final r = o.planet?.r ?? o.moon?.r;
      if (r == null) continue;
      final behind = (o.at.$3 - at.$3) / r,
          cut = behind <= 0
              ? o.px
              : (behind >= 1 ? 0.0 : o.px * math.sqrt(1 - behind * behind)),
          c = Offset(o.at.$1, o.at.$2);
      if (cut < .5 || (c - all.center).distance > reach + cut) continue;
      canvas.clipPath(
        Path()
          ..fillType = PathFillType.evenOdd
          ..addRect(all)
          ..addOval(Rect.fromCircle(center: c, radius: cut)),
      );
    }
    if (star) {
      final lit = math.exp(-math.pow((s.opened - 1.05) * 2.6, 2)).toDouble();
      _drawGlow(
        canvas,
        at,
        (.62 + .5 * lit) * k,
        5.5,
        2,
        _open(at) *
            (.34 +
                .05 * math.sin(t * 1.3) +
                2.2 * lit +
                (age >= 0 ? age * 1.6 : 0)),
        age >= 0 ? _starColor : const [.45, .62, 1],
      );
    }
    if (s.flash > .02) {
      _drawGlow(canvas, at, 1.1 * k, 9, 2, s.flash * 3.5, const [1, .88, .76]);
    }
    if (star) {
      _drawGlow(
        canvas,
        at,
        px,
        3.4,
        1,
        (1 + kick * .8) + (age >= 0 ? age * 1.3 : 0),
        _starColor,
      );
    }
    if (s.flash > .01) {
      _drawGlow(canvas, at, (.4 + since * 3) * k, 3.4, 1, s.flash * 3, const [
        1,
        .86,
        .7,
      ]);
    }
    canvas.restore();
  }

  /// How much of the star's middle no nearer planet covers.
  double _open((double, double, double) at) {
    var open = 1.0;
    for (final d in _discs) {
      if (d.star || d.w >= at.$3) continue;
      final dx = d.x - at.$1, dy = d.y - at.$2;
      open = math.min(
        open,
        ((math.sqrt(dx * dx + dy * dy) - d.r) / 16 + .5).clamp(0.0, 1.0),
      );
    }
    return open;
  }

  void _drawGlow(
    Canvas canvas,
    (double, double, double) at,
    double px,
    double reach,
    double kind,
    num power,
    List<double> color, [
    double dx = 0,
    double dy = 0,
    double bx = 0,
    double by = 0,
  ]) {
    if (px <= 0 || power <= .002) return;
    setFloats(_glow, [
      at.$1,
      at.$2,
      px,
      reach,
      1 / (px * _dpr),
      kind,
      power.toDouble(),
      scene.time % 3600,
      dx,
      dy,
      ...color,
      bx,
      by,
    ]);
    canvas.drawRect(
      Rect.fromCircle(
        center: Offset(at.$1, at.$2),
        radius: px * reach,
      ).intersect(Rect.fromLTWH(0, 0, scene.width, scene.height)),
      Paint()
        ..shader = _glow
        ..blendMode = BlendMode.plus,
    );
  }

  // ---- planets ----

  void _drawPlanet(Canvas canvas, _Thing o, Planet p) {
    final s = scene,
        hot = _hot[p.cat.id] ?? 0,
        fill = s.ember ? .95 : mix(.80, .20, ease(s.close)),
        sun = s.view(p.at * (-1 / p.r));
    _drawBall(
      canvas,
      o.at,
      o.px,
      p.at,
      p.r,
      p.look,
      p.rgb,
      Planet.seedOf(p.slot),
      hot + s.flash * .6,
      fill,
    );
    if (p.cat.budget > 0) {
      final tl = .45 + rnd(p.slot) * .35, an = p.slot * 1.9, big = o.px * _dpr;
      setFloats(_ring, [
        o.at.$1, o.at.$2, o.px, 1 / big, p.r / o.at.$3, //
        ..._v(s.view(V3(math.cos(an), 0, math.sin(an)))),
        ..._v(
          s.view(
            V3(
              -math.sin(an) * math.cos(tl),
              math.sin(tl),
              math.cos(an) * math.cos(tl),
            ),
          ),
        ),
        ..._v(sun), ...p.rgb, ..._lc,
        p.amount / p.cat.budget,
        _dim,
        s.intro * p.grown,
        s.time % 3600,
        ((big - 24) / 60).clamp(0.0, 1.0),
      ]);
      // its near side reaches farther than its radius
      canvas.drawCircle(
        Offset(o.at.$1, o.at.$2),
        o.px * 2.05 / math.max(.4, 1 - 2.05 * p.r / o.at.$3),
        Paint()..shader = _ring,
      );
    }
    final l = math.max(1e-4, math.sqrt(sun.x * sun.x + sun.y * sun.y));
    _drawGlow(
      canvas,
      o.at,
      o.px,
      1.7,
      0,
      .95 * _dim + hot * 2.5,
      [for (var i = 0; i < 3; i++) p.rgb[i] * _lc[i]],
      sun.x / l,
      sun.y / l,
    );
  }

  void _drawBall(
    Canvas canvas,
    (double, double, double) at,
    double px,
    V3 place,
    double r,
    WorldLook look,
    List<double> rgb,
    double seed,
    double hot,
    double fill,
  ) {
    final s = scene, big = px * _dpr;
    // the world's own turn, seen from here
    final a = (s.time * .09 + seed) % tau,
        ca = math.cos(a),
        sa = math.sin(a),
        ct = math.cos(.35),
        st = math.sin(.35);
    List<double> own(V3 v) {
      final x = v.x * ct - v.y * st, y = v.x * st + v.y * ct;
      return [x * ca - v.z * sa, y, x * sa + v.z * ca];
    }

    final painted = art.world(look),
        sheet = painted ?? art.world(WorldLook.moon)!,
        lc = painted != null
            ? _lc
            : [for (var i = 0; i < 3; i++) _lc[i] * rgb[i] * 1.6];
    _ball.setImageSampler(0, sheet, filterQuality: FilterQuality.low);
    setFloats(_ball, [
      at.$1,
      at.$2,
      px,
      math.min(.5, math.max(.004, 1.6 / big)),
      (math.log(163 / big) / math.ln2 - .35).clamp(0.0, 4.0), //
      painted != null ? look.kind.toDouble() : 1,
      const [.12, .04, 0.0, .10, .12, .55, .62][look.kind],
      s.time % 3600,
      hot,
      _dim,
      fill,
      ...own(s.rt),
      ...own(s.up),
      ...own(s.fw),
      ..._v(s.view(place * (-1 / r))),
      ...rgb,
      ...lc,
    ]);
    canvas.drawCircle(Offset(at.$1, at.$2), px, Paint()..shader = _ball);
  }

  // ---- comets ----

  /// A bill's comet: a heart of ice, and up close the light round it and its
  /// two tails. An overdue one has turned warm.
  void _drawComet(Canvas canvas, _Thing o, Comet c) {
    final s = scene,
        near = ease(c.near),
        k = s.lens / o.at.$3,
        blue = _either(c.warm, const [.20, .48, 1.0], const [1.0, .42, .16]);
    // an overdue one glows amber from afar as well
    if (c.warm > 0) {
      _drawGlow(
        canvas,
        o.at,
        20 * s.scale,
        1,
        6,
        (.62 + .14 * math.sin(s.time * 1.6)) * c.warm * (1 - s.close) * s.intro,
        const [1.0, .55, .18],
      );
    }
    if (near > .01) {
      final pulse = .9 + .1 * math.sin(s.time * 1.9),
          pale = _either(c.warm, const [.36, .72, 1.0], const [1.0, .66, .34]),
          white = _either(c.warm, const [.75, .92, 1.0], const [1.0, .88, .70]);
      for (final (size, power, color) in [
        (120, .20, blue),
        (70, .24, pale),
        (36, .22, white),
      ]) {
        _drawGlow(
          canvas,
          o.at,
          size * 7.5 / o.at.$3 * s.scale,
          1,
          6,
          power * near * pulse,
          color,
        );
      }
      // straight away from the star, and one that is left behind in a curve
      final gas = s.view(c.at * .40),
          dust = s.view(c.at * .30),
          bend = s.view(V3(-c.at.z, 0, c.at.x) * .12);
      _drawGlow(canvas, o.at, k, 2.6, 5, .60 * near, blue, gas.x, gas.y);
      _drawGlow(
        canvas,
        o.at,
        k,
        2.6,
        5,
        .46 * near,
        const [1, .68, .38],
        dust.x,
        dust.y,
        bend.x,
        bend.y,
      );
    }
    if (o.at.$1 > 0 && o.at.$1 < s.width && o.at.$2 > 0 && o.at.$2 < s.height) {
      drawn['b:${c.bill.id}'] = 1;
    }
    final rgb = _either(
      c.warm,
      [.72 - .30 * near, .88 - .36 * near, 1 - .42 * near],
      [.80 - .20 * near, .62 - .24 * near, .50 - .26 * near],
    );
    _drawBody(
      canvas,
      s.view(c.at),
      o.at,
      o.px,
      (c.nth * 3.1 + 2.3) % 900,
      false,
      rgb,
      c.near,
    );
  }

  static List<double> _either(double k, List<double> a, List<double> b) => [
    for (var i = 0; i < 3; i++) mix(a[i], b[i], k),
  ];
  static int _packed(List<double> c) => _rgb(c[0], c[1], c[2]);

  // ---- the belt's rocks ----

  static final _coarse = _Shape.ball(false), _fine = _Shape.ball(true);
  final _tri = Float32List(380 * 80 * 6);
  final _triColor = Int32List(380 * 80 * 3);
  final _corner = Float64List(42 * 3);
  final _near = <_Near>[];

  /// From far to near, each behind the things that are nearer than it is.
  void _sortRocks() {
    _near.clear();
    final s = scene;
    for (final r in s.rocks) {
      if (r.shown < .02) continue;
      final at = s.project(V3(r.x, r.y, r.z)), w = at.$3;
      if (w < .2) continue;
      if (r.shown > .5 &&
          at.$1 > 0 &&
          at.$1 < s.width &&
          at.$2 > 0 &&
          at.$2 < s.height) {
        drawn.update('c:${r.of.cat.id}', (n) => n + 1, ifAbsent: () => 1);
      }
      if (r.of.kind == 1) continue;
      var i = 0;
      while (i < _things.length && _things[i].at.$3 >= w) {
        i++;
      }
      final px = r.wide * s.intro * r.shown * s.lens / w;
      _near.add(_Near(r, at, px, i));
      // a large one hides the dots behind it
      if ((r.of.gathered > .5 || s.close > .5) && px > 6) {
        _discs.add(
          _Disc(at.$1, at.$2, px * (r.of.kind == 0 ? .5 : .8), w - r.wide * .6),
        );
      }
    }
    _near.sort((a, b) {
      final c = b.at.$3.compareTo(a.at.$3);
      return c != 0 ? c : a.rock.id - b.rock.id;
    });
  }

  void _drawRocks(Canvas canvas, int slot) {
    var n = 0;
    for (final o in _near) {
      if (o.slot != slot) continue;
      final r = o.rock, px = o.px;
      if (px < .15 ||
          o.at.$1 < -px * 2 ||
          o.at.$1 > scene.width + px * 2 ||
          o.at.$2 < -px * 2 ||
          o.at.$2 > scene.height + px * 2) {
        continue;
      }
      // what is visited has a real surface, and so has a large one beside it
      final near = math.max(
        r.of.gathered,
        scene.close * ((px * _dpr - 8) / 12).clamp(0.0, 1.0),
      );
      if (near <= .30) {
        n = _facets(
          scene.view(V3(r.x, r.y, r.z)),
          o.at,
          px,
          r.seed,
          r.of.kind == 0,
          r.of.rgb,
          n,
        );
        continue;
      }
      n = _drawFacets(canvas, n);
      _drawBody(
        canvas,
        scene.view(V3(r.x, r.y, r.z)),
        o.at,
        px,
        r.seed,
        r.of.kind == 0,
        r.of.rgb,
        near,
      );
    }
    _drawFacets(canvas, n);
  }

  int _drawFacets(Canvas canvas, int n) {
    if (n > 0) {
      final v = ui.Vertices.raw(
        ui.VertexMode.triangles,
        Float32List.sublistView(_tri, 0, n * 2),
        colors: Int32List.sublistView(_triColor, 0, n),
      );
      canvas.drawVertices(v, BlendMode.dst, Paint());
      v.dispose();
    }
    return 0;
  }

  /// The turn a rock has now: what its own three axes look like from here.
  static (double, double, double, double) _spin(double t, double seed) {
    final f = seed * 3.7, a = (t * (.4 + f - f.floorToDouble()) + seed) % tau;
    return (math.cos(a), math.sin(a), math.cos(seed * 2), math.sin(seed * 2));
  }

  static V3 _towardsLight(V3 place) =>
      (place.unit * -1 + const V3(0, 0, .55)).unit;

  /// One rock or crystal that grows a real surface as [near] goes from 0 to 1.
  void _drawBody(
    Canvas canvas,
    V3 place,
    (double, double, double) at,
    double px,
    double seed,
    bool ice,
    List<double> rgb,
    double near,
  ) {
    final show = ((near - .30) / .45).clamp(0.0, 1.0);
    // the flat sides go once the surface stands over them: at once, their
    // corners outside it would blink
    final flat = 1 - ((near - .75) / .2).clamp(0.0, 1.0);
    if (flat > 0) {
      _drawFacets(canvas, _facets(place, at, px, seed, ice, rgb, 0, flat));
    }
    if (show <= 0) return;
    final s = scene;
    final (ca, sa, ce, se) = _spin(s.time, seed);
    // back from here to the rock's own axes
    List<double> own(V3 v) {
      final x = ce * v.x + se * v.y, y = -se * v.x + ce * v.y;
      return [ca * x + sa * v.z, y, -sa * x + ca * v.z];
    }

    // the shader's own limit is 1.61, a crystal 1.9 times as long
    final big = px * _dpr, reach = ice ? 3.1 : 1.62;
    setFloats(_rock, [
      at.$1,
      at.$2,
      px,
      1 / big,
      ice ? 1 : 0,
      seed % 40,
      (math.log(163 / big) / math.ln2 - .35).clamp(0.0, 4.0),
      _dim,
      show, //
      ...own(s.rt),
      ...own(s.up),
      ...own(s.fw),
      ..._v(_towardsLight(place)),
      ...rgb,
      ..._lc,
    ]);
    canvas.drawRect(
      Rect.fromCircle(center: Offset(at.$1, at.$2), radius: px * reach),
      Paint()..shader = _rock,
    );
  }

  /// Adds the flat lit sides of a rock from corner [n] on. From afar that is
  /// all it needs.
  int _facets(
    V3 from,
    (double, double, double) at,
    double px,
    double seed,
    bool ice,
    List<double> k,
    int n, [
    double solid = 1,
  ]) {
    if (px < .15) return n;
    final s = scene, shape = px * _dpr > 14 ? _fine : _coarse;
    // the 80 sides grow out of the 20: no step where one takes over
    final finer = ease(((px * _dpr - 14) / 14).clamp(0.0, 1.0)),
        alpha = (solid * 255).round();
    final (ca, sa, ce, se) = _spin(s.time, seed);
    final rt = s.rt, up = s.up, fw = s.fw, p = shape.points;
    for (var i = 0; i < p.length; i += 3) {
      final w =
          (((p[i] * 3.1).floorToDouble() + seed) * 12.9 +
          ((p[i + 1] * 3.1).floorToDouble() + seed) * 78.2 +
          ((p[i + 2] * 3.1).floorToDouble() + seed) * 37.7);
      final h = math.sin(w) * 43758.5453,
          big = .72 + .5 * (h - h.floorToDouble());
      final x0 = p[i] * (ice ? .5 : 1) * big,
          y0 = p[i + 1] * (ice ? 1.9 : 1) * big,
          z0 = p[i + 2] * (ice ? .6 : 1) * big;
      final x1 = ca * x0 - sa * z0,
          z = sa * x0 + ca * z0,
          x = ce * x1 - se * y0,
          y = se * x1 + ce * y0;
      _corner[i] = x * rt.x + y * rt.y + z * rt.z;
      _corner[i + 1] = x * up.x + y * up.y + z * up.z;
      _corner[i + 2] = x * fw.x + y * fw.y + z * fw.z;
    }
    if (finer < 1) {
      for (final (at, a, b) in shape.halves) {
        for (var q = 0; q < 3; q++) {
          _corner[at * 3 + q] = mix(
            (_corner[a * 3 + q] + _corner[b * 3 + q]) / 2,
            _corner[at * 3 + q],
            finer,
          );
        }
      }
    }
    final l = _towardsLight(from);
    for (final f in shape.faces) {
      final i = f.$1 * 3, j = f.$2 * 3, m = f.$3 * 3, c = _corner;
      final ax = c[j] - c[i],
          ay = c[j + 1] - c[i + 1],
          az = c[j + 2] - c[i + 2],
          bx = c[m] - c[i],
          by = c[m + 1] - c[i + 1],
          bz = c[m + 2] - c[i + 2];
      final nz = ax * by - ay * bx;
      if (nz <= 0) continue;
      final nx = ay * bz - az * by,
          ny = az * bx - ax * bz,
          len = math.sqrt(nx * nx + ny * ny + nz * nz),
          dl = (nx * l.x + ny * l.y + nz * l.z) / len,
          d = math.max(0.0, dl);
      final shine = ice
          ? math.pow(math.max(0, 2 * dl * nz / len - l.z), 9) * 1.1
          : 0.0;
      var rgb = alpha;
      for (var q = 0; q < 3; q++) {
        final v = ice
            ? mix(k[q], q == 0 ? .75 : (q == 1 ? .9 : 1), .6) *
                      (.16 + .9 * d) *
                      _lc[q] +
                  shine
            : mix(k[q], .6, .25) * (.05 + 1.35 * d) * _lc[q] * _dim +
                  k[q] * .04;
        rgb = rgb << 8 | (math.sqrt(v.clamp(0.0, 1.0)) * 255).round();
      }
      for (final v in [i, j, m]) {
        _tri[n * 2] = at.$1 + c[v] * px;
        _tri[n * 2 + 1] = at.$2 - c[v + 1] * px;
        _triColor[n++] = rgb;
      }
    }
    return n;
  }

  // ---- points of light ----

  static const _most = 9000;
  final _xf = Float32List(_most * 4), _rect = Float32List(_most * 4);
  final _dotColor = Int32List(_most);
  int _n = 0;

  static int _rgb(double r, double g, double b) =>
      (r.clamp(0.0, 1.0) * 255).round() << 16 |
      (g.clamp(0.0, 1.0) * 255).round() << 8 |
      (b.clamp(0.0, 1.0) * 255).round();
  static final _white = _rgb(1, 1, 1);

  /// One dot. [own] leaves the star out of what can hide it: its own lights
  /// sit on its surface.
  void _dot(
    double x,
    double y,
    double z,
    double size,
    int rgb,
    double a, {
    bool own = false,
  }) {
    if (_n >= _most || a < .008) return;
    final s = scene,
        e = s.eyeAt,
        rt = s.rt,
        up = s.up,
        fw = s.fw,
        dx = x - e.x,
        dy = y - e.y,
        dz = z - e.z;
    final w = s.far - (dx * fw.x + dy * fw.y + dz * fw.z);
    if (w < .1) return;
    final k = s.lens / w,
        sx = s.cx + (dx * rt.x + dy * rt.y + dz * rt.z) * k,
        sy = s.cy - (dx * up.x + dy * up.y + dz * up.z) * k;
    if (sx < -8 || sx > s.width + 8 || sy < -8 || sy > s.height + 8) return;
    final px = math.max(size * 15 / w * s.scale, 1 / _dpr);
    for (final h in _discs) {
      if (w <= h.w || (own && h.star)) continue;
      final ex = sx - h.x, ey = sy - h.y, d = ex * ex + ey * ey;
      if (d < h.r * h.r) return;
      // a large one fades as it slips behind
      final edge = h.r + px / 2;
      if (px > 2 && d < edge * edge) a *= (math.sqrt(d) - h.r) / (px / 2);
    }
    if (a < .008) return;
    final dev = px * _dpr,
        lv = dev <= 5 ? 0 : (dev <= 10 ? 1 : (dev <= 22 ? 2 : 3)),
        src = 4.0 * (1 << lv),
        i = _n * 4,
        left = PlanetArt.dotLeft[lv];
    _xf[i] = px / src;
    _xf[i + 1] = 0;
    _xf[i + 2] = sx - px / 2;
    _xf[i + 3] = sy - px / 2;
    _rect[i] = left;
    _rect[i + 1] = 0;
    _rect[i + 2] = left + src;
    _rect[i + 3] = src;
    _dotColor[_n++] = (a >= 1 ? 255 : (a * 255).round()) << 24 | rgb;
  }

  void _drawDots(Canvas canvas) {
    _n = 0;
    final s = scene,
        t = s.time,
        step = quality.stride,
        intro = s.intro,
        gone = s.gone,
        since = s.since,
        ember = s.ember,
        rt = s.rt,
        up = s.up,
        fw = s.fw;
    final eye = s.eyeAt + fw * s.far;

    for (final b in s.rocks) {
      if (b.shown < .02 || (b.of.kind != 1 && b.of.kind != 2)) continue;
      final c = _rgb(b.of.rgb[0], b.of.rgb[1], b.of.rgb[2]);
      if (b.of.kind == 1) {
        final tw = .55 + .45 * math.sin(t * (1.5 + b.twinkle) + b.id);
        _dot(
          b.x,
          b.y,
          b.z,
          7 + b.spark * 6,
          c,
          .5 * tw * intro * b.shown * _dim,
        );
        _dot(b.x, b.y, b.z, 2.6 + b.spark * 1.6, _white, tw * intro * b.shown);
      } else {
        final head = _rgb(1, .9, .8),
            d = s.tipped(
              V3(math.sin(b.angle) * .43, 0, -math.cos(b.angle) * .43),
            );
        for (var e = 1; e < 22; e += step) {
          final f = e / 22;
          _dot(
            b.x + d.x * f,
            b.y + d.y * f,
            b.z + d.z * f,
            2.6 * (1 - f * .7),
            e < 4 ? head : c,
            (1 - f) * (1 - f) * .75 * intro * b.shown,
          );
        }
      }
    }

    // the orbits, bright just behind each planet
    final keep = (1 - (s.blown ? ease(gone) : 0)) * intro * (1 - s.close * .6);
    if (keep > .02) {
      for (final p in s.planets) {
        final c = _rgb(p.rgb[0], p.rgb[1], p.rgb[2]),
            o = p.orbit,
            lean = o * p.lean,
            i = p.slot;
        for (var e = 0; e < 130; e += step) {
          final f = e / 130,
              a = p.angle - f * tau,
              g = 1 - f,
              g2 = g * g,
              at = s.tipped(
                V3(math.cos(a) * o, math.sin(a + i) * lean, math.sin(a) * o),
              );
          _dot(
            at.x,
            at.y,
            at.z,
            .8 + g * .7,
            c,
            (.09 + .62 * g2 * g2 * g) * keep * p.grown,
          );
        }
      }
    }

    // the star's own lights, or what the burst threw out
    final sa = t * .18 % tau,
        cs = math.cos(sa),
        sn = math.sin(sa),
        lights = _lights;
    if (!ember && s.starR > .01) {
      final c = s.age >= 0
              ? _rgb(_starColor[0], _starColor[1], _starColor[2])
              : _rgb(.66, .77, 1),
          r = s.starR;
      for (var i = 0; i < 2400; i += step) {
        final lx = lights[i * 3],
            ly = lights[i * 3 + 1],
            lz = lights[i * 3 + 2],
            x = lx * cs - lz * sn,
            z = lx * sn + lz * cs,
            face = x * fw.x + ly * fw.y + z * fw.z;
        if (face < 0) continue;
        final tw = .5 + .5 * math.sin(t * 1.7 + rnd(i) * 40);
        // fades in as it comes round the edge, so none blinks there
        _dot(
          x * r,
          ly * r,
          z * r,
          1.35,
          c,
          (.22 + .78 * tw * tw * tw) *
              (.3 + face) *
              intro *
              math.min(1, face * 9),
          own: true,
        );
      }
      final c2 = _rgb(.6, .72, 1);
      for (var l = 0; l < 4; l++) {
        final ph = (t * .09 + l * .27) % 1,
            high = math.sin(ph * math.pi),
            e1 = (l * 577 + 90) * 3,
            e2 = (l * 577 + 123) * 3;
        for (var i = 0; i < 70; i += step) {
          final f = i / 69,
              x = mix(lights[e1], lights[e2], f),
              y = mix(lights[e1 + 1], lights[e2 + 1], f),
              z = mix(lights[e1 + 2], lights[e2 + 2], f);
          final n =
              r *
              (1 + math.sin(f * math.pi) * high * .42) /
              math.max(1e-6, math.sqrt(x * x + y * y + z * z));
          _dot(
            (x * cs - z * sn) * n,
            y * n,
            (x * sn + z * cs) * n,
            1.3 + rnd(i + l) * .9,
            c2,
            .55 * high * (.5 + .5 * math.sin(t * 4 + i + l * 1.7 + .6)),
          );
        }
      }
    }
    if (s.blown && gone > .02) {
      final young = since < .6;
      for (var i = 0; i < 2400; i += step) {
        final lx = lights[i * 3],
            ly = lights[i * 3 + 1],
            lz = lights[i * 3 + 2],
            r1 = rnd(i),
            r2 = rnd(i + 5000);
        final f =
                s.starR0 * .22 +
                (1 - math.exp(-since * (.9 + r1))) * (1.5 + r2 * 5.5),
            al = math.exp(-since * (.28 + r1 * .5)) * gone;
        _dot(
          (lx * cs - lz * sn) * f,
          ly * f,
          (lx * sn + lz * cs) * f,
          1.5 + r2 * 2.6 * al,
          young ? _rgb(1, .82, .6) : _rgb(1, .36 + .3 * r1, .16),
          al,
        );
      }
      if (since < 3.5) {
        final r = since * 2.6,
            al = math.exp(-since * 1.1) * .9,
            c = _rgb(1, .62, .36);
        for (var i = 0; i < 420; i += step) {
          final a = i / 420 * tau;
          _dot(math.cos(a) * r, 0, math.sin(a) * r, 2.6, c, al);
        }
      }
    }

    // stars stretched by speed
    if (s.rush > .01) {
      final cool = _rgb(.62, .78, 1), sand = _rgb(1, .86, .72);
      for (var i = 0; i < 270; i += step) {
        final a = rnd(i + 11) * tau,
            rr = 1.1 + rnd(i + 311) * 7,
            z0 = 40 - (rnd(i + 611) * 40 + t * 46) % 40,
            ca = math.cos(a) * rr,
            sa = math.sin(a) * rr,
            c = rnd(i + 911) > .7 ? sand : cool;
        final x = eye.x + rt.x * ca + up.x * sa,
            y = eye.y + rt.y * ca + up.y * sa,
            zz = eye.z + rt.z * ca + up.z * sa,
            fade = math.min(1, (40 - z0) / 10);
        for (var e = 0; e < 18; e++) {
          final z = z0 * (1 + e * .0135 * s.rush);
          if (z < .7) continue;
          _dot(
            x - fw.x * z,
            y - fw.y * z,
            zz - fw.z * z,
            1 + z * .10,
            c,
            s.rush * .95 * math.pow(1 - e / 18, .7) * fade,
          );
        }
      }
    }

    // dust falling into the hole
    if (s.hole > .02) {
      for (var i = 0; i < 520; i += step) {
        final u = rnd(i + 71),
            ph = (t * (.05 + .07 * u) + rnd(i + 171)) % 1,
            r = mix(3.1, .92, math.pow(ph, .8).toDouble()),
            a = rnd(i + 271) * tau + 7 * math.pow(ph, 2.2) + t * .12;
        final h = (rnd(i + 371) - .5) * .22 * (1 - ph),
            c = math.cos(a) * r,
            d = math.sin(a) * r;
        _dot(
          diskU.x * c + diskW.x * d + diskN.x * h,
          diskU.y * c + diskW.y * d + diskN.y * h,
          diskU.z * c + diskW.z * d + diskN.z * h,
          .9 + u * 1.1,
          _rgb(1, .46 + .4 * ph, .20 + .45 * ph),
          s.hole * .55 * math.sin(math.pi * ph),
        );
      }
    }

    // now and then, a shooting star
    if (s.opened > 5 && !s.still) {
      final n = (t / 8.5).floor(), e = t - n * 8.5 - rnd(n + 5) * 4;
      if (e > 0 && e < 1.1) {
        final x0 = (rnd(n + 21) - .5) * 8,
            y0 = 3 + rnd(n + 31) * 3.5,
            way = rnd(n + 41) > .5 ? 1 : -1,
            c = _rgb(.86, .94, 1);
        for (var i = 0; i < 34; i++) {
          final d = e * 9 - i * .075, x = x0 + way * d * .92, y = y0 - d * .42;
          _dot(
            eye.x - fw.x * 34 + rt.x * x + up.x * y,
            eye.y - fw.y * 34 + rt.y * x + up.y * y,
            eye.z - fw.z * 34 + rt.z * x + up.z * y,
            4.4 * (1 - i / 38),
            c,
            math.sin(math.pi * e / 1.1) * math.pow(1 - i / 34, 1.6) * .95,
          );
        }
      }
    }

    // dust near the lens
    final near = ember ? _rgb(1, .6, .42) : _rgb(.6, .74, 1);
    for (var i = 0; i < 26; i += step) {
      final z = 2.2 + rnd(i + 1200) * 5,
          x = ((rnd(i + 1300) + t * .006 * (.5 + rnd(i))) % 1 - .5) * z * .75,
          y = (rnd(i + 1400) - .5) * z * 1.3 + math.sin(t * .2 + i) * .05;
      _dot(
        eye.x - fw.x * z + rt.x * x + up.x * y,
        eye.y - fw.y * z + rt.y * x + up.y * y,
        eye.z - fw.z * z + rt.z * x + up.z * y,
        1.1 + rnd(i + 1500) * 1.6,
        near,
        .055 * intro,
      );
    }
    final dust = _rgb(.6, .62, .72);
    for (var i = 0; i < 260 && gone < .98; i += step) {
      final a = rnd(i + 40) * tau + t * .05,
          r = 3.34 + (rnd(i + 440) - .5) * .7,
          at = s.tipped(
            V3(math.cos(a) * r, (rnd(i + 840) - .5) * .3, math.sin(a) * r),
          );
      _dot(at.x, at.y, at.z, .9, dust, .16 * intro * (1 - gone));
    }

    // bills on their way: closer means sooner
    if (!s.below) {
      for (final c in s.comets) {
        final tail = _packed(
              _either(c.warm, const [.55, .86, 1], const [1, .70, .42]),
            ),
            size = 1.4 + 2.4 * c.share,
            on = ease(c.near),
            x = c.at.x,
            y = c.at.y,
            z = c.at.z;
        for (var e = 0; e < 60; e += step) {
          final f = e / 60, o = 1 + f * .26, w = f * .12, g = 1 - f;
          _dot(
            x * o + (rnd(e + c.nth * 9) - .5) * w,
            y * o + (rnd(e + 70) - .5) * w,
            z * o + (rnd(e + 130) - .5) * w,
            size * (1 - f * .7),
            f < .08 ? _white : tail,
            g * g * .85 * intro * (1 - s.close),
          );
        }
        if (on < .02) continue;
        // jets from its heart
        final ice = _packed(
              _either(c.warm, const [.75, .92, 1], const [1, .86, .66]),
            ),
            gas = _packed(
              _either(c.warm, const [.50, .80, 1], const [1, .60, .30]),
            ),
            dust = _rgb(1, .86, .66);
        for (var e = 0; e < 220; e += step) {
          final jet = e % 4,
              ph = (t * (.16 + .05 * jet) + rnd(e + 5600)) % 1,
              a = jet * 1.7 + t * .25,
              d = .045 + ph * .20,
              w = ph * .05,
              o = 1 + ph * ph * .05;
          _dot(
            x * o + math.cos(a) * d + (rnd(e + 5800) - .5) * w,
            y * o + math.sin(a * 1.3) * d + (rnd(e + 6000) - .5) * w,
            z * o + math.sin(a) * d + (rnd(e + 6200) - .5) * w,
            .7 + ph * 1.6,
            ice,
            .55 * math.pow(1 - ph, 1.6) * on,
          );
        }
        // grains in both tails
        for (var e = 0; e < 1500; e += step) {
          final f = math.pow(rnd(e + 2000 + c.nth), 1.6).toDouble(),
              sand = e % 3 == 0,
              o = 1 + f * (sand ? .30 : .42),
              an = rnd(e + 3300) * tau;
          final w =
                  (.045 + f * (sand ? .42 : .16)) *
                  (rnd(e + 2900) < .5 ? -1 : 1) *
                  rnd(e + 3100),
              bend = sand ? f * f * .10 : 0.0;
          final glint = .7 + .3 * math.sin(t * 3 - f * 14 + e);
          _dot(
            x * o + math.cos(an) * w - z * bend,
            y * o + math.sin(an) * w,
            z * o + math.cos(an + 1.7) * w + x * bend,
            .5 + 1.1 * rnd(e + 3500),
            sand ? dust : gas,
            math.pow(1 - f, 1.5) * .5 * glint * on,
          );
        }
      }
    }

    // money leaving the star for its category
    for (final q in s.flights) {
      final to = s.place(q.id), e0 = t - q.since;
      if (to == null) continue;
      final (at, r0, rgb) = to;
      final c = _rgb(rgb[0], rgb[1], rgb[2]);
      for (var e = 0; e < 120; e += step) {
        final f = e0 / 1.2 - e * .0036;
        if (f <= 0 || f >= 1) continue;
        final d = ease(f);
        _dot(
          at.x * d,
          at.y * d + math.sin(d * math.pi) * .9,
          at.z * d,
          5.5 - e * .04,
          e < 7 ? _white : c,
          1 - e / 120,
        );
      }
      if (e0 > 1.2) {
        final d = e0 - 1.2, r = r0 * (1.1 + d * 2.4);
        for (var e = 0; e < 90; e += step) {
          final a = e / 90 * tau, x = math.cos(a) * r, y = math.sin(a) * r;
          _dot(
            at.x + rt.x * x + up.x * y,
            at.y + rt.y * x + up.y * y,
            at.z + rt.z * x + up.z * y,
            2,
            c,
            math.exp(-d * 3),
          );
        }
      }
    }

    dotCount = _n;
    if (_n == 0) return;
    canvas.drawRawAtlas(
      art.dots,
      Float32List.sublistView(_xf, 0, _n * 4),
      Float32List.sublistView(_rect, 0, _n * 4),
      Int32List.sublistView(_dotColor, 0, _n),
      BlendMode.modulate,
      null,
      Paint()
        ..blendMode = BlendMode.plus
        ..filterQuality = FilterQuality.low,
    );
  }

  /// 2400 places spread evenly over a ball.
  static final Float32List _lights = () {
    final v = Float32List(2400 * 3);
    for (var i = 0; i < 2400; i++) {
      final y = 1 - (i + .5) / 1200,
          r = math.sqrt(math.max(0, 1 - y * y)),
          a = i * 2.39996;
      v[i * 3] = math.cos(a) * r;
      v[i * 3 + 1] = y;
      v[i * 3 + 2] = math.sin(a) * r;
    }
    return v;
  }();
}

class _Thing {
  _Thing(this.at, this.px, this.order, {this.planet, this.moon, this.comet});
  final (double, double, double) at;
  final double px;
  final int order;
  final Planet? planet;
  final Moon? moon;
  final Comet? comet;
}

/// A rock of this frame, drawn just before thing number [slot].
class _Near {
  _Near(this.rock, this.at, this.px, this.slot);
  final Rock rock;
  final (double, double, double) at;
  final double px;
  final int slot;
}

/// What hides the dots behind it.
class _Disc {
  _Disc(this.x, this.y, this.r, this.w, {this.star = false});
  final double x, y, r, w;
  final bool star;
}

/// A ball of 20 flat sides, or of 80 for a rock seen up close.
class _Shape {
  _Shape(this.points, this.faces, this.halves);
  final Float64List points;
  final List<(int, int, int)> faces;

  /// The corners between two others: which, and the two.
  final List<(int, int, int)> halves;

  static _Shape ball(bool fine) {
    final f = (1 + math.sqrt(5)) / 2;
    final v = [
      for (final p in [
        V3(-1, f, 0),
        V3(1, f, 0),
        V3(-1, -f, 0),
        V3(1, -f, 0),
        V3(0, -1, f),
        V3(0, 1, f), //
        V3(0, -1, -f),
        V3(0, 1, -f),
        V3(f, 0, -1),
        V3(f, 0, 1),
        V3(-f, 0, -1),
        V3(-f, 0, 1),
      ])
        p.unit,
    ];
    var faces = const [
      (0, 11, 5),
      (0, 5, 1),
      (0, 1, 7),
      (0, 7, 10),
      (0, 10, 11),
      (1, 5, 9),
      (5, 11, 4),
      (11, 10, 2),
      (10, 7, 6),
      (7, 1, 8), //
      (3, 9, 4),
      (3, 4, 2),
      (3, 2, 6),
      (3, 6, 8),
      (3, 8, 9),
      (4, 9, 5),
      (2, 4, 11),
      (6, 2, 10),
      (8, 6, 7),
      (9, 8, 1),
    ];
    final halves = <(int, int, int)>[];
    if (fine) {
      final made = <(int, int), int>{};
      int half(int a, int b) => made[a < b ? (a, b) : (b, a)] ??= () {
        halves.add((v.length, a, b));
        v.add((v[a] + v[b]).unit);
        return v.length - 1;
      }();
      faces = [
        for (final (a, b, c) in faces)
          ...() {
            final x = half(a, b), y = half(b, c), z = half(c, a);
            return [(a, x, z), (x, b, y), (z, y, c), (x, y, z)];
          }(),
      ];
    }
    return _Shape(
      Float64List.fromList([
        for (final p in v) ...[p.x, p.y, p.z],
      ]),
      faces,
      halves,
    );
  }
}
