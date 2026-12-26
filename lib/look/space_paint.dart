import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;

import 'look_colors.dart' show kBlockInk;
import 'planets_month.dart' show worldOf;

// How space draws. Nothing here has a shader program or a clock: a page at
// rest paints nothing, and a row of a list draws two small pictures.

/// The most light a pixel may have where words can stand over it: the red of
/// a balance below zero, the darkest text there is, still reads at 4.5 to 1.
const double kSkyLight = 0.06;

/// The same under words in LookColors.ink alone, a day's number.
const double kDayLight = 0.165;

/// The pictures in assets/space, read once when space first draws. A painter
/// that uses one is told when it is there; till then it draws something
/// plainer.
class SpacePictures extends ChangeNotifier {
  SpacePictures._();
  static final instance = SpacePictures._();

  static const _names = ['planets', 'sky', 'star', 'ember', 'system'];
  final _all = <String, ui.Image>{};
  Future<void>? _reading;
  int _tries = 0;

  /// Null until it is read, or where it cannot be.
  ui.Image? operator [](String name) {
    // What failed is tried again as something draws it, a few times.
    if (!_all.containsKey(name) && _tries < 3) read();
    return _all[name];
  }

  /// Reads those not here yet. The app waits for it before its first frame
  /// in space, so that no page shows without them.
  Future<void> read() => _reading ??= _readAll();

  Future<void> _readAll() async {
    _tries++;
    final before = _all.length;
    await Future.wait([
      for (final n in _names)
        if (!_all.containsKey(n)) _read(n),
    ]);
    // Room for another try.
    if (_all.length < _names.length) _reading = null;
    if (_all.length > before) notifyListeners();
  }

  Future<void> _read(String name) async {
    try {
      final data = await rootBundle.load('assets/space/$name.webp');
      final codec = await ui.instantiateImageCodec(data.buffer.asUint8List());
      _all[name] = (await codec.getNextFrame()).image;
      codec.dispose();
    } catch (e) {
      debugPrint('No picture of $name: $e');
    }
  }

  /// As before anything was read.
  @visibleForTesting
  void forget() {
    _all.clear();
    _reading = null;
    _tries = 0;
  }
}

/// All of [picture] over [to].
void _picture(
  Canvas canvas,
  ui.Image picture,
  Rect to, [
  FilterQuality quality = FilterQuality.medium,
]) => canvas.drawImageRect(
  picture,
  Rect.fromLTWH(0, 0, picture.width.toDouble(), picture.height.toDouble()),
  to,
  Paint()..filterQuality = quality,
);

/// The sky behind a page. It stands still and is the same on every page.
class SkyPainter extends CustomPainter {
  SkyPainter() : super(repaint: SpacePictures.instance);

  /// Drawn once for each size a page has.
  static final _kept = <(Size, bool), ui.Picture>{};

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final clouds = SpacePictures.instance['sky'];
    final key = (size, clouds != null);
    if (_kept.length > 3 && !_kept.containsKey(key)) {
      _kept.remove(_kept.keys.first)!.dispose();
    }
    canvas.drawPicture(_kept[key] ??= _draw(size, clouds));
  }

  static ui.Picture _draw(Size size, ui.Image? clouds) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..clipRect(Offset.zero & size);
    if (clouds != null) {
      // From the top: pages of other heights have the same sky.
      final high = size.width * clouds.height / clouds.width;
      final to = Rect.fromLTWH(0, 0, size.width, high);
      _picture(canvas, clouds, to, FilterQuality.low);
    }
    final random = math.Random(5);
    // Where words can stand the stars are faint, none lighter than
    // kSkyLight, so that none reads as a full stop.
    const cell = 44.0;
    const faint = [Color(0xFF394261), Color(0xFF4C3F50), Color(0xFF364659)];
    // By colour and width, so that a few strokes draw them all.
    final stars = <(Color, double), List<Offset>>{};
    for (var y = 0.0; y < 3000; y += cell) {
      for (var x = 0.0; x < 1600; x += cell) {
        final at = Offset(
          x + random.nextDouble() * cell,
          y + random.nextDouble() * cell,
        );
        final big = random.nextDouble(), color = faint[random.nextInt(3)];
        if (big < 0.15 || !size.contains(at)) continue;
        final width = 0.9 + (big * big * 3).round() * 0.43;
        (stars[(color, width)] ??= []).add(at);
      }
    }
    stars.forEach(
      (star, at) => canvas.drawPoints(
        ui.PointMode.points,
        at,
        Paint()
          ..color = star.$1
          ..strokeWidth = star.$2
          ..strokeCap = StrokeCap.round,
      ),
    );
    // The bright ones keep to the page's edges, where nothing is written, a
    // few to a page: more of them read as a string of lights.
    const white = Color(0xFFDCE4FF);
    for (var y = 70.0; y < size.height; y += 120 + random.nextDouble() * 170) {
      final inside = 2.5 + random.nextDouble() * 4, big = random.nextDouble();
      final at = Offset(random.nextBool() ? inside : size.width - inside, y);
      canvas
        ..drawCircle(
          at,
          4.5,
          Paint()
            ..shader = ui.Gradient.radial(at, 4.5, [
              white.withValues(alpha: 0.30 * big),
              white.withValues(alpha: 0),
            ]),
        )
        ..drawCircle(
          at,
          0.5 + big * 0.7,
          Paint()..color = white.withValues(alpha: 0.45 + 0.5 * big),
        );
    }
    return recorder.endRecording();
  }

  @override
  bool shouldRepaint(SkyPainter old) => false;
}

/// The world of [id], a category's or anything else's, in [color] round
/// [centre]: the planets' own in 3D, tinted, with a little of its light
/// round it. [shown] fades it, from 0 to 1.
void drawPlanet(
  Canvas canvas,
  Offset centre,
  double radius, {
  required String id,
  required Color color,
  double shown = 1,
}) {
  final sheet = SpacePictures.instance['planets'];
  if (sheet == null) {
    canvas.drawCircle(
      centre,
      radius,
      Paint()
        ..shader = ui.Gradient.radial(
          centre - Offset(radius * 0.4, radius * 0.4),
          radius * 1.5,
          [
            color.withValues(alpha: shown),
            Color.lerp(Colors.black, color, 0.25)!.withValues(alpha: shown),
          ],
        ),
    );
    return;
  }
  // Nine worlds on the left, the light of their own on the right.
  final cell = sheet.width / 6, world = worldOf(id);
  final from = Rect.fromLTWH(world % 3 * cell, world ~/ 3 * cell, cell, cell);
  final at = [
    RSTransform.fromComponents(
      rotation: 0,
      // The ball is 170 of a cell's 208.
      scale: radius * 2 * 208 / 170 / cell,
      anchorX: cell / 2,
      anchorY: cell / 2,
      translateX: centre.dx,
      translateY: centre.dy,
    ),
  ];
  void draw(Rect from, Color tint, BlendMode mode) => canvas.drawAtlas(
    sheet,
    at,
    [from],
    [tint.withValues(alpha: shown)],
    BlendMode.modulate,
    null,
    Paint()
      ..filterQuality = FilterQuality.medium
      ..blendMode = mode,
  );
  draw(from, color, BlendMode.srcOver);
  draw(
    from.shift(Offset(cell * 3, 0)),
    Color.lerp(Colors.white, color, 0.55)!,
    BlendMode.plus,
  );
}

/// [drawPlanet] filling its box, or [share] of it, and with an [icon] a dark
/// moon in front of it that carries the icon.
class PlanetPainter extends CustomPainter {
  final String id;
  final Color color;
  final IconData? icon;
  final double share;

  PlanetPainter(this.id, this.color, {this.icon, this.share = 1})
    : super(repaint: SpacePictures.instance);

  @override
  void paint(Canvas canvas, Size size) {
    final side = size.shortestSide;
    drawPlanet(
      canvas,
      size.center(Offset.zero),
      side / 2 * share,
      id: id,
      color: color,
    );
    final icon = this.icon;
    if (icon == null) return;
    final r = side * 0.25;
    final at = Offset(size.width - r + 2, size.height - r + 2);
    canvas
      ..drawCircle(at, r, Paint()..color = const Color(0xFF0B0E1C))
      ..drawCircle(
        at,
        r - 0.5,
        Paint()
          ..color = color.withValues(alpha: 0.75)
          ..style = PaintingStyle.stroke,
      );
    final glyph = TextPainter(
      text: TextSpan(
        text: String.fromCharCode(icon.codePoint),
        style: TextStyle(
          fontSize: r * 1.36,
          height: 1,
          fontFamily: icon.fontFamily,
          package: icon.fontPackage,
          color: Colors.white,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    glyph
      ..paint(canvas, at - glyph.size.center(Offset.zero))
      ..dispose();
  }

  @override
  bool shouldRepaint(PlanetPainter old) =>
      old.id != id || old.color != color || old.icon != icon;
}

/// Where a block's planet stands: in the top right corner, the bottom right
/// one or between them, a little over the block's edge.
enum PlanetSpot { top, middle, bottom }

/// The light of a dark block: its colour from the top right corner and round
/// its edge, and its planet as large as its [words] leave room for. No planet
/// where it would be too small to tell.
class SpaceBlockPainter extends CustomPainter {
  final String id;
  final Color color;
  final List<Rect> words;

  /// The planet of a block that moves: its spot stays, its radius eases with
  /// the block. Null: the best for the block as it is drawn.
  final (PlanetSpot, double)? planet;

  SpaceBlockPainter({
    required this.id,
    required this.color,
    this.words = const [],
    this.planet,
  }) : super(repaint: SpacePictures.instance);

  /// Below this radius a planet does not show; it fades in above it.
  static const double least = 6;
  static double shown(double radius) => ((radius - least) / 4).clamp(0.0, 1.0);

  static Offset centre(PlanetSpot spot, double radius, Size size) {
    // It goes past the block's edges by 0.24 of its radius.
    final in_ = radius * 0.76;
    return Offset(size.width - in_, switch (spot) {
      PlanetSpot.top => in_,
      PlanetSpot.middle => size.height / 2,
      PlanetSpot.bottom => size.height - in_,
    });
  }

  /// The radius of the largest planet at [spot] clear of [words].
  static double roomAt(PlanetSpot spot, Size size, List<Rect> words) {
    var r = math.min(40.0, size.shortestSide * 0.42);
    for (; r > 0; r -= 0.5) {
      final at = centre(spot, r, size);
      final clear = words.every((w) {
        final near = Offset(
          at.dx.clamp(w.left, w.right),
          at.dy.clamp(w.top, w.bottom),
        );
        return (at - near).distance >= r + 5;
      });
      if (clear) break;
    }
    return math.max(0, r);
  }

  /// The spot with the most room and its radius, the first of equals.
  static (PlanetSpot, double) best(Size size, List<Rect> words) {
    var best = (PlanetSpot.top, -1.0);
    for (final spot in PlanetSpot.values) {
      final r = roomAt(spot, size, words);
      if (r > best.$2) best = (spot, r);
    }
    return best;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final box = Offset.zero & size;
    canvas
      ..drawRect(
        box,
        Paint()
          ..shader = ui.Gradient.radial(
            Offset(size.width, 0),
            math.max(60, size.longestSide * 1.05),
            [color.withValues(alpha: 0.30), color.withValues(alpha: 0.05)],
          ),
      )
      ..drawRRect(
        RRect.fromRectAndRadius(box.deflate(0.5), const Radius.circular(10)),
        Paint()
          ..color = color.withValues(alpha: 0.38)
          ..style = PaintingStyle.stroke,
      );
    final (spot, r) = planet ?? best(size, words);
    if (r <= least) return;
    drawPlanet(
      canvas,
      centre(spot, r, size),
      r,
      id: id,
      color: color,
      shown: shown(r),
    );
  }

  @override
  bool shouldRepaint(SpaceBlockPainter old) =>
      old.id != id ||
      old.color != color ||
      old.planet != planet ||
      !listEquals(old.words, words);
}

/// What is still yours to spend: the star's blue from the top right corner,
/// or dark with a red edge when it is less than nothing, as its words are
/// red then.
class SpaceYoursPainter extends CustomPainter {
  final bool bad;

  const SpaceYoursPainter({required this.bad});

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 4 || size.height < 4) return;
    final box = RRect.fromRectAndRadius(
      (Offset.zero & size).deflate(1),
      const Radius.circular(10),
    );
    canvas
      ..drawRRect(
        box,
        Paint()
          ..shader = ui.Gradient.radial(
            Offset(size.width, 0),
            size.longestSide * 1.15,
            bad
                ? const [Color(0xFF1B1F33), Color(0xFF0C1020)]
                : const [Color(0xFF2B3F97), Color(0xFF12172C)],
          ),
      )
      ..drawRRect(
        box,
        Paint()
          ..color = bad ? const Color(0xFFE0705E) : const Color(0xFF8AA0F5)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
  }

  @override
  bool shouldRepaint(SpaceYoursPainter old) => old.bad != bad;
}

/// The blue star, its light reaching past its box.
class StarPainter extends CustomPainter {
  StarPainter() : super(repaint: SpacePictures.instance);

  @override
  void paint(Canvas canvas, Size size) {
    final centre = size.center(Offset.zero), r = size.shortestSide / 2;
    final light = r * 1.28;
    canvas.drawCircle(
      centre,
      light,
      Paint()
        ..shader = ui.Gradient.radial(
          centre,
          light,
          const [Color(0xB3587AFF), Color(0x66587AFF), Color(0x00587AFF)],
          [r * 0.94 / light, r * 1.03 / light, 1],
        ),
    );
    if (SpacePictures.instance['star'] case final star?) {
      // The ball is 0.735 of its picture across.
      _picture(
        canvas,
        star,
        Rect.fromCircle(center: centre, radius: r * 0.97 / 0.735),
      );
    } else {
      canvas.drawCircle(
        centre,
        r,
        Paint()
          ..shader = ui.Gradient.radial(centre, r, const [
            Color(0xFF0A1030),
            Color(0xFF2C49C4),
          ]),
      );
    }
    canvas.drawCircle(
      centre,
      r * 0.955,
      Paint()
        ..color = const Color(0xFFA9BCFF)
        ..style = PaintingStyle.stroke
        ..strokeWidth = r / 16,
    );
  }

  @override
  bool shouldRepaint(StarPainter old) => false;
}

/// One of the pictures by its [name], as high as its box and as wide as it
/// is, in the middle.
class SpacePicturePainter extends CustomPainter {
  final String name;

  SpacePicturePainter(this.name) : super(repaint: SpacePictures.instance);

  @override
  void paint(Canvas canvas, Size size) {
    final picture = SpacePictures.instance[name];
    if (picture == null) return;
    _picture(
      canvas,
      picture,
      Rect.fromCenter(
        center: size.center(Offset.zero),
        width: size.height * picture.width / picture.height,
        height: size.height,
      ),
    );
  }

  @override
  bool shouldRepaint(SpacePicturePainter old) => old.name != name;
}

/// A comet at the end of [path] with its tail along it, thinner and fainter
/// towards the start.
void drawComet(Canvas canvas, List<Offset> path) {
  final head = path.last;
  if (path.length > 1) {
    final line = Path()..moveTo(path.first.dx, path.first.dy);
    for (final p in path.skip(1)) {
      line.lineTo(p.dx, p.dy);
    }
    for (final (width, color) in const [
      (15.0, Color(0x2E6E91FF)),
      (7.0, Color(0x5982A5FF)),
      (2.5, Color(0xFFE6EDFF)),
    ]) {
      canvas.drawPath(
        line,
        Paint()
          ..shader = ui.Gradient.linear(path.first, head, [
            color.withValues(alpha: color.a * 0.35),
            color,
          ])
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = StrokeCap.round,
      );
    }
  }
  canvas
    ..drawCircle(
      head,
      20,
      Paint()
        ..shader = ui.Gradient.radial(
          head,
          20,
          const [Color(0xE682A5FF), Color(0x5982A5FF), Color(0x0082A5FF)],
          const [0.2, 0.5, 1],
        ),
    )
    ..drawCircle(head, 6.5, Paint()..color = Colors.white);
}

/// A comet across its box, down to the left.
class CometPainter extends CustomPainter {
  const CometPainter();

  @override
  void paint(Canvas canvas, Size size) => drawComet(canvas, [
    Offset(size.width * 0.96, size.height * 0.16),
    Offset(size.width * 0.26, size.height * 0.60),
  ]);

  @override
  bool shouldRepaint(CometPainter old) => false;
}

/// A day as a star, larger and warmer the more it cost. [share] is 1 for the
/// day that cost most, 0 for one with nothing, which is a ring.
class DayStarPainter extends CustomPainter {
  final double share;

  const DayStarPainter(this.share);

  /// Never lighter than [kDayLight]: the day's number stands on it.
  static Color warmth(double share) {
    const cool = Color(0xFF3E62D6), warm = Color(0xFFB05218);
    const between = Color(0xFF8C54AA);
    return share < 0.5
        ? Color.lerp(cool, between, share * 2)!
        : Color.lerp(between, warm, share * 2 - 1)!;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final centre = size.center(Offset.zero), half = size.shortestSide / 2;
    if (share <= 0) {
      canvas.drawCircle(
        centre,
        half * 0.66,
        Paint()
          ..color = const Color(0xFF39436E)
          ..style = PaintingStyle.stroke
          ..strokeWidth = math.min(1.2, half * 0.14),
      );
      return;
    }
    final color = warmth(share), r = half * (0.52 + 0.46 * math.sqrt(share));
    canvas.drawCircle(
      centre,
      r,
      Paint()
        ..shader = ui.Gradient.radial(
          centre,
          r,
          [color, color, color.withValues(alpha: 0)],
          [0, 0.45 + 0.25 * share, 1],
        ),
    );
    if (share < 0.3) return;
    // Its glint, over and under the words.
    final bright = Color.lerp(color, Colors.white, 0.72)!;
    for (final way in const [-1.0, 1.0]) {
      final a = centre + Offset(0, way * half * 0.72);
      final b = centre + Offset(0, way * half * (0.82 + 0.34 * share));
      canvas.drawLine(
        a,
        b,
        Paint()
          ..shader = ui.Gradient.linear(a, b, [
            bright,
            bright.withValues(alpha: 0),
          ])
          ..strokeWidth = math.min(1.6, half * 0.1)
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  @override
  bool shouldRepaint(DayStarPainter old) => old.share != share;
}

/// A round mark in [color] with the light on it from the top left: what is a
/// square elsewhere. Dark words on it read as on the plain colour.
BoxDecoration spaceBall(Color color) => BoxDecoration(
  shape: BoxShape.circle,
  gradient: RadialGradient(
    center: const Alignment(-0.45, -0.5),
    radius: 1,
    colors: [
      Color.lerp(color, Colors.white, 0.25)!,
      color,
      Color.lerp(color, kBlockInk, 0.35)!,
    ],
    stops: const [0, 0.62, 1],
  ),
);
