import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Which world to paint: its kind, its seed and its colour.
@immutable
class WorldLook {
  const WorldLook(this.kind, this.seed, this.color);
  final int kind;
  final double seed;
  final Color color;

  /// The plain cratered moon that payments use.
  static const moon = WorldLook(1, 5.3, Color(0xFF9E9EA8));

  @override
  bool operator ==(Object other) =>
      other is WorldLook &&
      other.kind == kind &&
      other.seed == seed &&
      other.color == color;
  @override
  int get hashCode => Object.hash(kind, seed, color);
}

/// The scene's shader programs and the pictures they paint once: every world,
/// the clouds and deep space. About 6 MB of graphics memory a world and 11 MB
/// for the rest.
///
/// Painting is cut into passes of at most a quarter of a million pixels, each
/// waited for before the next, so frames are drawn in between.
class PlanetArt {
  PlanetArt._(this._programs);

  /// Every program with how many numbers and pictures it takes. The first
  /// seven draw the scene, the others only paint.
  static const _all = [
    ('ball', 29, 2),
    ('sky', 24, 1),
    ('glow', 15, 0),
    ('star', 9, 0),
    ('ring', 25, 0),
    ('hole', 12, 0),
    ('rock', 27, 1), //
    ('space', 2, 0),
    ('clouds', 2, 0),
    ('slope', 3, 1),
    ('world0', 7, 0),
    ('world1', 7, 0),
    ('world2', 7, 0),
    ('world3', 7, 0),
    ('world4', 7, 0),
    ('world5', 7, 0),
    ('world6', 7, 0),
  ];

  /// How many of them draw the scene.
  static const drawing = 7;

  /// Where the shader files are listed in pubspec.yaml.
  static const folder = 'shaders';

  static const _w = 1024, _h = 512;
  static const skySize = Size(2048, 1024);

  /// How steep each kind of ground is.
  static const _steep = [.35, .55, .55, .60, .35, .55, .55];

  final Map<String, ui.FragmentProgram> _programs;
  final _worlds = <WorldLook, ui.Image>{};
  final _asked = <WorldLook, Future<void>>{};
  late ui.Image sky, clouds, dots;
  late final ui.Image _blank;
  bool _dead = false;

  /// Goes up when the sky, the clouds or the moon are other pictures than
  /// before.
  int version = 0;

  /// Lets tests keep the painted pictures between runs: software drawing takes
  /// minutes over what a phone does in a moment.
  @visibleForTesting
  static Future<ui.Image> Function(
    String name,
    Future<ui.Image> Function() paint,
  )?
  debugKeep;
  static Future<ui.Image> _kept(
    String name,
    Future<ui.Image> Function() paint,
  ) => debugKeep?.call(name, paint) ?? paint();

  /// Loads the shaders and paints the pictures. [onShaders] gets it as soon as
  /// [warm] can be used, long before the pictures are there. When one cannot
  /// be painted, those already there are let go of.
  static Future<PlanetArt> load(
    Iterable<WorldLook> worlds, {
    void Function(PlanetArt art)? onShaders,
  }) async {
    final art = PlanetArt._({
      for (final (n, _, _) in _all)
        n: await ui.FragmentProgram.fromAsset('$folder/planets_$n.frag'),
    });
    final made = <ui.Image>[];
    try {
      made.add(
        art._blank = await _draw(
          4,
          4,
          (c) => c.drawColor(const Color(0xFF808080), BlendMode.src),
        ),
      );
      // each program is drawn once, very small, and waited for: the graphics
      // chip gets it ready now and not in the middle of a burst or a new month
      for (var i = 0; i < _all.length; i++) {
        (await _draw(8, 8, (c) => art.warm(c, i))).dispose();
      }
      onShaders?.call(art);
      made.add(art.dots = await _dotSheet());
      made.add(art.sky = await art._paintSky());
      // A driver that runs the program and draws nothing says so only here: the
      // sky is opaque everywhere.
      if (await _empty(art.sky)) throw StateError('the painted sky is empty');
      made.add(art.clouds = await art._paintClouds());
      await art.want([WorldLook.moon, ...worlds]);
      return art;
    } catch (_) {
      art._letGo(made);
      rethrow;
    }
  }

  Future<ui.Image> _paintSky() => _kept(
    'sky',
    () => _strips(
      'space',
      skySize.width.toInt(),
      skySize.height.toInt(),
      const [],
    ),
  );
  Future<ui.Image> _paintClouds() => _kept(
    'clouds',
    () async => _sheet(await _strips('clouds', _w, _h, const []), 1),
  );

  Future<ui.Image> _keptWorld(WorldLook l) => _kept(
    'world${l.kind}_${l.seed}_${l.color.toARGB32().toRadixString(16)}',
    () => _paintWorld(l),
  );

  /// Draws program number [i] in the corner of [canvas]; nothing once the
  /// pictures are gone, which whoever waits for them may not know yet.
  void warm(Canvas canvas, int i) {
    if (_dead) return;
    final (name, floats, pictures) = _all[i];
    final s = shader(name);
    setFloats(s, List.filled(floats, 1));
    for (var p = 0; p < pictures; p++) {
      s.setImageSampler(p, _blank, filterQuality: FilterQuality.low);
    }
    final paint = Paint()
      ..shader = s
      ..blendMode = name == 'glow' ? BlendMode.plus : BlendMode.srcOver;
    canvas.drawRect(const Rect.fromLTWH(0, 0, 4, 4), paint);
    canvas.drawCircle(const Offset(6, 2), 2, paint);
    s.dispose();
  }

  // ---- after a long time in the background ----

  /// A few pixels of a picture. All of them are opaque there, so one that was
  /// lost cannot look the same.
  static bool _differ(Uint8List a, Uint8List b) {
    for (var k = 0; k < a.length; k++) {
      if ((a[k] - b[k]).abs() > 12) return true;
    }
    return false;
  }

  static Future<bool> _empty(ui.Image i) async {
    final b = await _mark(i);
    return [for (var k = 3; k < b.length; k += 4) b[k]].any((a) => a < 200);
  }

  static Future<Uint8List> _mark(ui.Image i) async {
    final small = await _draw(16, 4, (c) {
      for (var k = 0; k < 4; k++) {
        c.drawImageRect(
          i,
          Rect.fromLTWH(
            i.width * (.04 + k * .14),
            i.height * (.10 + k * .10),
            i.width * .05,
            i.height * .05,
          ),
          Rect.fromLTWH(k * 4.0, 0, 4, 4),
          _copy,
        );
      }
    });
    final b = await small.toByteData();
    small.dispose();
    return b!.buffer.asUint8List();
  }

  final _marks = <ui.Image, Uint8List>{};

  Future<bool> _lost(ui.Image i) async {
    final was = _marks[i], now = await _mark(i);
    if (was == null) {
      _marks[i] = now;
      return false;
    }
    return _differ(now, was);
  }

  /// Remembers what the pictures look like, to know later whether they are
  /// still there.
  Future<void> remember() async {
    bool mine(ui.Image i) =>
        !_dead &&
        (i == dots || i == sky || i == clouds || _worlds.containsValue(i));
    _marks.removeWhere((i, _) => !mine(i));
    for (final i in [dots, sky, clouds, ..._worlds.values]) {
      if (mine(i) && !_marks.containsKey(i)) await _lost(i);
    }
  }

  /// Paints again what the phone has thrown away, telling [onLost] first.
  /// True when there was anything.
  Future<bool> heal({void Function()? onLost}) async {
    var any = false;
    Future<void> check(
      ui.Image? Function() now,
      Future<ui.Image> Function() paint,
      void Function(ui.Image) put,
    ) async {
      final old = _dead ? null : now();
      if (old == null ||
          !_marks.containsKey(old) ||
          !await _lost(old) ||
          _dead) {
        return;
      }
      if (!any) onLost?.call();
      any = true;
      final should = _marks[old]!, fresh = await paint();
      // if even the new one is not as it should be, painting does not work yet
      // and the old one stays
      if (_dead ||
          now() != old ||
          _differ(await _mark(fresh), should) ||
          _dead ||
          now() != old) {
        return fresh.dispose();
      }
      put(fresh);
      _marks.remove(old);
      old.dispose();
      version++;
    }

    await check(() => dots, _dotSheet, (i) => dots = i);
    await check(() => sky, _paintSky, (i) => sky = i);
    await check(() => clouds, _paintClouds, (i) => clouds = i);
    for (final l in _worlds.keys.toList()) {
      await check(() => _worlds[l], () => _keptWorld(l), (i) => _worlds[l] = i);
    }
    if (any) await remember();
    return any;
  }

  /// Empties every picture, as a phone that lost them would.
  @visibleForTesting
  Future<void> debugLose() async {
    Future<ui.Image> empty(ui.Image i) async {
      final e = await _draw(i.width, i.height, (_) {});
      _marks[e] = _marks.remove(i)!;
      i.dispose();
      return e;
    }

    dots = await empty(dots);
    sky = await empty(sky);
    clouds = await empty(clouds);
    for (final l in _worlds.keys.toList()) {
      _worlds[l] = await empty(_worlds[l]!);
    }
    version++;
  }

  /// Every shader made from now on is added to it, for tests that count them.
  @visibleForTesting
  static List<ui.FragmentShader>? debugShaders;

  ui.FragmentShader shader(String name) {
    final s = _programs[name]!.fragmentShader();
    debugShaders?.add(s);
    return s;
  }

  ui.Image? world(WorldLook look) => _worlds[look];
  bool has(Iterable<WorldLook> looks) => looks.every(_worlds.containsKey);

  /// Paints the worlds that are not there yet, and waits for those that
  /// somebody else asked for.
  Future<void> want(Iterable<WorldLook> looks) async {
    for (final l in looks) {
      if (_dead || _worlds.containsKey(l)) continue;
      final painting = _asked[l] ??= _paint(l);
      try {
        await painting;
      } catch (_) {
        // so that it is painted when somebody tries again
        if (_asked[l] == painting) _asked.remove(l);
        rethrow;
      }
    }
  }

  Future<void> _paint(WorldLook l) async {
    final img = await _keptWorld(l);
    // let go of meanwhile, or let go of and asked for once more
    if (_dead || !_asked.containsKey(l) || _worlds.containsKey(l)) {
      img.dispose();
    } else {
      _worlds[l] = img;
    }
  }

  /// Lets go of every world that is not in [looks].
  void keepOnly(Set<WorldLook> looks) {
    bool gone(WorldLook l) => l != WorldLook.moon && !looks.contains(l);
    _asked.removeWhere((l, _) => gone(l));
    _worlds.removeWhere((l, img) {
      if (!gone(l)) return false;
      img.dispose();
      return true;
    });
  }

  void dispose() {
    if (!_dead) _letGo([_blank, sky, clouds, dots]);
  }

  void _letGo(List<ui.Image> pictures) {
    _dead = true;
    for (final i in [...pictures, ..._worlds.values]) {
      i.dispose();
    }
    _worlds.clear();
    _marks.clear();
  }

  static Future<ui.Image> _draw(
    int w,
    int h,
    void Function(Canvas c) paint,
  ) async {
    final r = ui.PictureRecorder();
    paint(Canvas(r));
    final pic = r.endRecording(), sight = _Sight.instance;
    try {
      while (true) {
        await sight.front;
        final left = sight.left;
        try {
          final img = await pic.toImage(w, h);
          if (sight.left == left) return img;
          img.dispose();
        } catch (_) {
          if (sight.left == left) rethrow;
        }
      }
    } finally {
      pic.dispose();
    }
  }

  static final _copy = Paint()..filterQuality = FilterQuality.none;

  /// Runs a painting program over a [w] by [h] picture, a strip at a time.
  Future<ui.Image> _strips(
    String program,
    int w,
    int h,
    List<double> more,
  ) async {
    final rows = (262144 / w).floor(), parts = <ui.Image>[];
    try {
      for (var y = 0; y < h; y += rows) {
        final s = shader(program);
        try {
          setFloats(s, [w.toDouble(), h.toDouble(), ...more]);
          parts.add(
            await _draw(w, math.min(rows, h - y), (c) {
              c.translate(0, -y.toDouble());
              c.drawRect(
                Rect.fromLTWH(0, y.toDouble(), w.toDouble(), rows.toDouble()),
                Paint()..shader = s,
              );
            }),
          );
        } finally {
          s.dispose();
        }
      }
      return await _draw(w, h, (c) {
        for (var i = 0; i < parts.length; i++) {
          c.drawImage(parts[i], Offset(0, (i * rows).toDouble()), _copy);
        }
      });
    } finally {
      for (final p in parts) {
        p.dispose();
      }
    }
  }

  Future<ui.Image> _paintWorld(WorldLook l) async {
    final u = [l.color.r, l.color.g, l.color.b, l.seed],
        name = 'world${l.kind}';
    final flat = <ui.Image>[];
    ui.FragmentShader? slope;
    try {
      for (final part in const [1.0, 0.0]) {
        flat.add(await _strips(name, _w, _h, [...u, part]));
      }
      final [heights, colour] = flat;
      final s = slope = shader('slope')..setImageSampler(0, heights);
      setFloats(s, [_w.toDouble(), _h.toDouble(), _steep[l.kind]]);
      final both = await _draw(_w, _h * 2, (c) {
        c.drawImage(colour, Offset.zero, _copy);
        c.translate(0, _h.toDouble());
        c.drawRect(
          Rect.fromLTWH(0, 0, _w.toDouble(), _h.toDouble()),
          Paint()..shader = s,
        );
      });
      return await _sheet(both, 2);
    } finally {
      for (final i in flat) {
        i.dispose();
      }
      slope?.dispose();
    }
  }

  /// Puts a globe laid flat on one sheet with four smaller copies of it, each
  /// half the one before, so that a small planet does not sparkle. Flutter
  /// pictures have no smaller copies of their own that a shader could read.
  Future<ui.Image> _sheet(ui.Image from, int layers) async {
    final sizes = [from];
    try {
      for (var l = 1; l < 5; l++) {
        final a = sizes.last, w = a.width ~/ 2, h = a.height ~/ 2;
        sizes.add(
          await _draw(
            w,
            h,
            (c) => c.drawImageRect(
              a,
              Offset.zero & Size(a.width.toDouble(), a.height.toDouble()),
              Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
              Paint()..filterQuality = FilterQuality.low,
            ),
          ),
        );
      }
      return await _draw(_w + _w ~/ 2 + 4, _h * layers, (c) {
        for (var l = 0; l < 5; l++) {
          final k = 1 / (1 << l), w = _w * k, h = _h * k;
          final x = l == 0 ? 0.0 : _w + 2.0,
              y = l == 0 ? 0.0 : _h * (1 - 2 * k);
          for (var p = 0; p < layers; p++) {
            c.save();
            c.clipRect(
              Rect.fromLTWH(x, y + p * _h, w + 2, h),
              doAntiAlias: false,
            );
            for (final turn in const [-1, 0, 1]) {
              c.drawImageRect(
                sizes[l],
                Rect.fromLTWH(0, p * h, w, h),
                Rect.fromLTWH(x + 1 + turn * w, y + p * _h, w, h),
                _copy,
              );
            }
            c.restore();
          }
        }
      });
    } finally {
      for (final s in sizes) {
        s.dispose();
      }
    }
  }

  /// A soft dot at 4, 8, 16 and 32 pixels, side by side.
  static const dotLeft = [0.0, 8.0, 20.0, 40.0];
  static Future<ui.Image> _dotSheet() => _draw(80, 32, (c) {
    double soft(double x) {
      final t = ((x - .15) / .85).clamp(0.0, 1.0);
      return 1 - t * t * (3 - 2 * t);
    }

    final stops = [for (var k = 0; k <= 10; k++) k / 10];
    for (var i = 0; i < 4; i++) {
      final d = 4.0 * (1 << i), o = dotLeft[i];
      c.drawRect(
        Rect.fromLTWH(o, 0, d, d),
        Paint()
          ..shader = ui.Gradient.radial(Offset(o + d / 2, d / 2), d / 2, [
            for (final s in stops) Color.fromRGBO(255, 255, 255, soft(s)),
          ], stops),
      );
    }
  });
}

void setFloats(ui.FragmentShader s, List<double> v) {
  for (var i = 0; i < v.length; i++) {
    s.setFloat(i, v[i]);
  }
}

/// Whether the app can be seen. A phone may take the graphics chip away from
/// one that cannot, and what is painted then may come out empty: painting
/// waits, and a pass that the app was left in is done again.
class _Sight with WidgetsBindingObserver {
  _Sight._() {
    WidgetsBinding.instance.addObserver(this);
  }
  static final instance = _Sight._();

  /// How many times the app was left.
  int left = 0;
  Completer<void>? _back;

  static bool _out(AppLifecycleState? s) =>
      s == AppLifecycleState.hidden ||
      s == AppLifecycleState.paused ||
      s == AppLifecycleState.detached;

  Future<void> get front async {
    while (_out(WidgetsBinding.instance.lifecycleState)) {
      await (_back ??= Completer()).future;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden) left++;
    if (_out(state) || _back == null) return;
    final back = _back!;
    _back = null;
    // once something is drawn on the screen again
    WidgetsBinding.instance.addPostFrameCallback((_) => back.complete());
    WidgetsBinding.instance.scheduleFrame();
  }
}
