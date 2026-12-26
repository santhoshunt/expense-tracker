import 'dart:math' as math;
import 'dart:ui';

import 'planets_scene.dart';

/// One name on the board: where it is and how strongly it shows.
class NamePlace {
  NamePlace(this.key);
  final String key;

  /// Half its width and height, as drawn.
  double halfW = 37, halfH = 19;

  /// Where it belongs, before it makes room for a neighbour.
  double homeX = 0, homeY = 0, _right = 0;

  /// How far it has to step aside, and how far it has got.
  double _dx = 0, _dy = 0, _x = 0, _y = 0;
  double opacity = 0, wanted = 0, _rank = 0, _wait = 0;
  bool _hidden = false;

  /// For a name that may stand anywhere round its planet: where that is, how
  /// large, and how far along the rim the name stands, wants to stand and
  /// moves. 0 and 1 are right below, a half is right above.
  double? _ring;
  double _px = 0, _py = 0, _vx = 0, _vy = 0, _u = 0, _pace = 0;

  /// How far off the rim it wants to stand, and stands. Only when there is no
  /// room right at it.
  double _off = 0;

  /// Where along the rim it wants to stand and how far off it.
  (double, double) _aim = (0, 0);
  double get _to => _aim.$1;
  double get _offTo => _aim.$2;
  bool _placed = false, _above = false;
  Offset at = Offset.zero;
  bool get showing => wanted > .05 && !_hidden;
}

/// Keeps names readable while everything turns. Each keeps a fixed rank, so
/// two never take turns; it slides away from a neighbour instead of blinking,
/// fades only after a while without room, and comes back only after a while
/// with room.
class NameBoard {
  final _all = <String, NamePlace>{};
  List<NamePlace> _live = const [];
  int _spot = 0;

  /// The belt's name, and whether the star is a black hole, whose disk is
  /// too bright to read a name on.
  NamePlace? _belt;
  bool _hot = false;
  double _sinceShuffle = 0;
  int _next = 0;

  NamePlace? operator [](String key) => _all[key];

  /// No name looks for another place: the scene is coming to rest, and one
  /// that sets off now would stop half way.
  bool hold = false;

  /// Every name is there and stands where it wants to stand.
  bool get settled => _live.every((n) {
    // a bill may be without room for long; its button in the foot stays
    if (n._hidden) return n.key.startsWith('b:') && n.opacity < .05;
    var left = n._to - n._u;
    left -= left.roundToDouble();
    return (n._ring == null || left.abs() < .006) &&
        (n.wanted - n.opacity).abs() < .05 &&
        (n._dx - n._x).abs() + (n._dy - n._y).abs() < 1.5;
  });

  double? _time;

  /// Places the names for the frame [scene] is at now, however long that is
  /// after the last one.
  void keepUp(
    PlanetsScene scene,
    Map<String, Size> sizes, {
    bool still = false,
  }) {
    final last = _time, gone = last == null ? 0.0 : scene.time - last;
    _time = scene.time;
    if (!still) return lay(scene, gone.clamp(0, .1), sizes);
    for (var i = 0; i < 6; i++) {
      lay(scene, null, sizes);
    }
  }

  /// Places every name of [scene] after [dt] seconds. A null [dt] settles at
  /// once, for a still picture. [sizes] are as drawn.
  void lay(PlanetsScene scene, double? dt, Map<String, Size> sizes) {
    final d = dt ?? 1, now = dt == null;
    final tags = scene.tags(_spot), here = <NamePlace>[];
    final low = scene.height - scene.bottom, w = scene.width;
    for (final t in tags) {
      final n = _all[t.key] ??= NamePlace(t.key), size = sizes[t.key];
      if (size != null) {
        n.halfW = size.width / 2;
        n.halfH = size.height / 2;
      }
      n._right = w;
      n._ring = t.key == Tag.star ? null : t.ring;
      n._above = t.above;
      if (d > 0 && !now) {
        // steady, and never far: a finger can turn it fast
        final k = math.min(1.0, d * 5), most = n._placed ? 40.0 : 0.0;
        n._vx += (((t.x - n._px) / d).clamp(-most, most) - n._vx) * k;
        n._vy += (((t.y - n._py) / d).clamp(-most, most) - n._vy) * k;
      } else if (now) {
        n._vx = n._vy = 0;
      }
      n._px = t.x;
      n._py = t.y;
      if (n._ring == null) {
        n.homeX = _within(n, t.x, w);
        n.homeY = _down(n, t);
      }
      n.wanted = t.shown;
      n._rank = t.rank;
      here.add(n);
    }
    here.sort((a, b) {
      final c = b._rank.compareTo(a._rank);
      return c != 0 ? c : a.key.compareTo(b.key);
    });
    final live = _live = [
          for (final n in here)
            if (n.wanted > .05) n,
        ],
        back = math.exp(-d * 2.5);
    final round = [
          for (final n in live)
            if (n._ring != null) n,
        ],
        discs = [
          for (final n in here)
            if (n._ring != null && n.key.startsWith('c:') && n.wanted > 0)
              (n, n._ring!),
        ];
    _belt = _all[Tag.smaller];
    _hot = scene.ember;
    if (round.isNotEmpty) {
      final s = tags.first, ring = s.ring ?? 0;
      if (!hold || now) {
        _choose(
          round,
          discs,
          ring > 1 ? (s.x, s.y, ring) : null,
          scene.top,
          low,
          turns: now ? 8 : 1,
          only: now ? null : _next++,
        );
      }
      _sinceShuffle += d;
      if (now || (_sinceShuffle > .3 && !hold)) {
        _sinceShuffle = 0;
        for (var i = 0; i < (now ? 5 : 1); i++) {
          if (!_shuffle(
            round,
            discs,
            ring > 1 ? (s.x, s.y, ring) : null,
            scene.top,
            low,
          )) {
            break;
          }
        }
      }
      for (final n in round) {
        // it slides along the rim, gently on and off
        var left = n._to - n._u;
        left -= left.roundToDouble();
        if (now) {
          n._u = n._to;
          n._off = n._offTo;
        } else {
          n._off += (n._offTo - n._off) * (1 - math.exp(-d * 5));
          n._pace += (left * 34 - n._pace * 11.6) * d;
          n._u += n._pace * d;
        }
        final o = _rim(n, n._u, n._off);
        n.homeX = _within(n, n._px + o.dx, w, -2);
        n.homeY = (n._py + o.dy).clamp(
          scene.top + n.halfH,
          math.max(scene.top + n.halfH, low - n.halfH),
        );
      }
    }
    for (final n in live) {
      n._dx = n._hidden ? 0 : n._dx * back;
      n._dy = n._hidden ? 0 : n._dy * back;
    }
    for (var turn = 0; turn < 8; turn++) {
      for (var i = 0; i < live.length; i++) {
        for (var j = i + 1; j < live.length; j++) {
          _part(live[i], live[j]);
        }
      }
    }
    for (var i = 0; i < live.length; i++) {
      final n = live[i];
      final least = n.key == Tag.smaller || n.key.startsWith('b:');
      bool free(double m) {
        // a planet's own name comes first, and nothing covers a planet
        if (least && discs.isNotEmpty) {
          // a bill's is judged by where it is going
          final b = n._ring != null
                  ? _letters(n, n._to, n._offTo, scene.top, low, 0)
                  : Rect.fromCenter(
                      center: Offset(n.homeX + n._dx, n.homeY + n._dy),
                      width: n.halfW * 2 - 12,
                      height: n.halfH * 2 - 6,
                    ),
              room = m > 0 ? .5 : 5.0;
          if (discs.any((p) => _gap(b, p.$1._px, p.$1._py, p.$2) < room)) {
            return false;
          }
          if (round.any(
            (o) =>
                o != n &&
                o.key.startsWith('c:') &&
                !o._hidden &&
                o.wanted > .05 &&
                _near(b, _letters(o, o._to, o._offTo, scene.top, low, 0)) <
                    (m > 0 ? 5 : 10),
          )) {
            return false;
          }
        }
        final y = n.homeY + n._dy;
        if (y - n.halfH < scene.top || y + n.halfH > low) return false;
        for (var k = 0; k < i; k++) {
          if (!live[k]._hidden && _overlaps(live[k], n, m)) return false;
        }
        return true;
      }

      if (!n._hidden) {
        n._wait = hold || free(7) ? 0 : n._wait + d;
        if (n._wait >
            (n._ring != null && n.key.startsWith('c:')
                ? 1.2
                : (least ? .1 : .35))) {
          n._hidden = true;
          n._wait = 0;
        }
      }
      if (n._hidden) {
        n._dx = n._dy = 0;
        if (n.key == Tag.smaller && !free(-4) && (now || n.opacity < .04)) {
          // where it can stay longest
          var best = double.negativeInfinity, at = _spot;
          void stand(int spot) {
            final t = scene.tags(spot).firstWhere((t) => t.key == Tag.smaller);
            n.homeX = _within(n, t.x, w);
            n.homeY = _down(n, t);
          }

          for (var s = 0; s < 12; s++) {
            stand(s);
            final b = Rect.fromCenter(
              center: Offset(n.homeX, n.homeY),
              width: n.halfW * 2 - 12,
              height: n.halfH * 2 - 6,
            );
            var room = math.min(b.top - scene.top, low - b.bottom);
            for (final ahead in const [0.0, 2.0, 4.0]) {
              for (final (p, r) in discs) {
                room = math.min(
                  room,
                  _gap(b, p._px + p._vx * ahead, p._py + p._vy * ahead, r),
                );
              }
              for (final o in round) {
                if (!o._hidden) {
                  room = math.min(
                    room,
                    _near(
                      b,
                      _letters(o, o._to, o._offTo, scene.top, low, ahead),
                    ),
                  );
                }
              }
            }
            if (room > best) {
              best = room;
              at = s;
            }
          }
          stand(_spot = at);
        }
        // Room taken only by a name of lower rank is had by waiting longer:
        // that one then makes way.
        n._wait = free(-4) ? n._wait + d : 0;
        final taken = live
            .skip(i + 1)
            .any((b) => !b._hidden && b.opacity > .5 && _overlaps(b, n, 12));
        // nor while another is still fading out there
        final a = Rect.fromCenter(
          center: Offset(n.homeX, n.homeY),
          width: n.halfW * 2 - 12,
          height: n.halfH * 2 - 6,
        );
        final last =
            !now &&
            live.any(
              (o) =>
                  o != n &&
                  o._hidden &&
                  o.opacity > .1 &&
                  _near(
                        a,
                        Rect.fromCenter(
                          center: o.at,
                          width: o.halfW * 2 - 12,
                          height: o.halfH * 2 - 6,
                        ),
                      ) <
                      3,
            );
        // nor while the scene comes to rest: it would stop half faded in
        if (!hold && !last && n._wait > (taken ? 1.2 : .45)) {
          n._hidden = false;
          n._wait = n._x = n._y = 0;
        }
      }
    }
    final follow = 1 - math.exp(-d * 14);
    for (final n in here) {
      if (!n._hidden) {
        n._x += (n._dx - n._x) * follow;
        n._y += (n._dy - n._y) * follow;
      }
      n.opacity +=
          ((n.showing ? n.wanted : 0) - n.opacity) * math.min(1, d * 6);
      n.at = Offset(
        _within(n, n.homeX + n._x, w, n._ring == null ? 4 : -2),
        n.homeY + n._y,
      );
    }
    // what has no place any more fades out where it was
    final placed = {for (final n in here) n.key};
    _all.removeWhere((k, n) {
      if (placed.contains(k)) return false;
      n.wanted = 0;
      n.opacity *= 1 - math.min(1, d * 6);
      return n.opacity < .01;
    });
  }

  // ---- round a planet ----

  /// The middle of [n] at [u] along the rim: the line the middle of a box
  /// follows when it is rolled round a ball, always just touching it.
  static Offset _rim(NamePlace n, double u, double off) {
    final w = n.halfW - 5,
        h = n.halfH - 3,
        r = n._ring! + 1 + off,
        q = r * math.pi / 2;
    var s = (u - u.floorToDouble()) * (4 * (w + h) + 4 * q);
    for (final (x, y) in const [(1, 1), (1, -1), (-1, -1), (-1, 1)]) {
      // half a side, a corner, half the next side
      final a = x == y ? w : h, b = x == y ? h : w;
      if (s <= a + q + b) {
        final t = ((s - a) / q).clamp(0.0, 1.0),
            along = math.min(s, a),
            back = math.max(0.0, s - a - q);
        final first = x == y
            ? Offset(x * along, y * (h + r))
            : Offset(x * (w + r), y * along);
        final last = x == y
            ? Offset(x * (w + r), y * (h - back))
            : Offset(x * (w - back), y * (h + r));
        if (s < a) return first;
        if (s > a + q) return last;
        final turn = t * math.pi / 2;
        return x == y
            ? Offset(x * (w + r * math.sin(turn)), y * (h + r * math.cos(turn)))
            : Offset(
                x * (w + r * math.cos(turn)),
                y * (h + r * math.sin(turn)),
              );
      }
      s -= a + q + b;
    }
    return Offset(0, h + r);
  }

  /// The letters of [n] when it stands at [u], kept on the free part of the
  /// screen. [ahead] is where its planet will be so many seconds from now.
  static Rect _letters(
    NamePlace n,
    double u,
    double off,
    double top,
    double low,
    double ahead,
  ) {
    final o = _rim(n, u, off), hw = n.halfW - 6, hh = n.halfH - 3;
    final x = _within(n, n._px + n._vx * ahead + o.dx, n._right, -2),
        y = (n._py + n._vy * ahead + o.dy).clamp(
          top + n.halfH,
          math.max(top + n.halfH, low - n.halfH),
        );
    return Rect.fromLTRB(x - hw, y - hh, x + hw, y + hh);
  }

  static double _gap(Rect b, double x, double y, double r) {
    final dx = x - x.clamp(b.left, b.right), dy = y - y.clamp(b.top, b.bottom);
    return math.sqrt(dx * dx + dy * dy) - r;
  }

  /// How bad a place is: covering another planet or another name most of all,
  /// then being near one, then being far from right below its own.
  double _cost(
    NamePlace n,
    double u,
    double off,
    List<NamePlace> names,
    List<(NamePlace, double)> discs,
    (double, double, double)? star,
    double top,
    double low,
    double ahead,
  ) {
    final b = _letters(n, u, off, top, low, ahead);
    var c = 0.0;
    for (final (p, r) in discs) {
      final g = _gap(b, p._px + p._vx * ahead, p._py + p._vy * ahead, r);
      if (p == n) {
        if (g < -2) c += 25 - g * 2;
      } else if (g < 7) {
        c += g > 0 ? (7 - g) * 1.6 : 22 - g * 3;
      }
    }
    for (final o in names) {
      if (o == n || o._hidden || !o._placed) continue;
      final a = _letters(o, o._to, o._offTo, top, low, ahead);
      final x = math.min(a.right, b.right) - math.max(a.left, b.left) + 7,
          y = math.min(a.bottom, b.bottom) - math.max(a.top, b.top) + 5;
      if (x > 0 && y > 0) {
        c += math.min(x / 7, y / 5) <= 1
            ? 12 * math.min(x / 7, y / 5)
            : 34 + math.min(x, y) * 2.5;
      }
    }
    // a bill keeps clear of the belt's name, and a planet's does if it can
    if (_belt case final o? when !o._hidden && o.wanted > .05) {
      final a = Rect.fromCenter(
        center: Offset(o.homeX + o._dx, o.homeY + o._dy),
        width: o.halfW * 2 - 12,
        height: o.halfH * 2 - 6,
      );
      if (_near(a, b) < 6) c += n._rank < o._rank ? 40 : 15;
    }
    if (star != null) {
      final g = _gap(b, star.$1, star.$2, star.$3);
      if (g < 0) {
        c += _hot ? math.min(20, 4 - g * .5) : math.min(8, 2 - g * .25);
      }
    }
    final away = (u - u.floorToDouble() - (n._above ? .5 : 0)).abs();
    return c + 12 * math.min(away, 1 - away) + off * .6;
  }

  static const _places = 28;

  /// It looks a moment ahead, so that a name sets off before anything gets in
  /// its way, and not when it is there.
  static const _soon = 1.1;
  double _worst(
    NamePlace n,
    double u,
    double off,
    List<NamePlace> names,
    List<(NamePlace, double)> discs,
    (double, double, double)? star,
    double top,
    double low,
  ) => math.max(
    _cost(n, u, off, names, discs, star, top, low, 0),
    _cost(n, u, off, names, discs, star, top, low, _soon),
  );

  /// The places round [n]: at the rim, or a little off it, and never by more
  /// than its planet is wide.
  static Iterable<(double, double)> _spots(NamePlace n, int step) sync* {
    final off = n.key.startsWith('c:') ? math.min(12.0, n._ring! * 1.5) : 12.0;
    for (var k = 0; k < _places; k++) {
      yield (k / _places, off * step / 2);
    }
  }

  /// When a name finds no good place because of where the others stand, gives
  /// it one and lets the others look again. Kept if all together are better.
  bool _shuffle(
    List<NamePlace> names,
    List<(NamePlace, double)> discs,
    (double, double, double)? star,
    double top,
    double low,
  ) {
    double all() => names.fold(
      0,
      (a, n) =>
          a +
          (n._hidden
              ? 0
              : _worst(n, n._to, n._offTo, names, discs, star, top, low)),
    );
    for (final n in names) {
      if (n._hidden ||
          _worst(n, n._to, n._offTo, names, discs, star, top, low) < 20) {
        continue;
      }
      final was = [for (final o in names) o._aim];
      var best = all() - 12;
      List<(double, double)>? to;
      final tries = [
        for (final step in const [0, 1, 2])
          for (final p in _spots(n, step))
            (p, _worst(n, p.$1, p.$2, const [], discs, star, top, low)),
      ]..sort((a, b) => a.$2.compareTo(b.$2));
      for (final (p, _) in tries.take(12)) {
        n._aim = p;
        _choose(
          [
            for (final o in names)
              if (o != n) o,
          ],
          discs,
          star,
          top,
          low,
          turns: 1,
          also: n,
        );
        final now = all();
        if (now < best) {
          best = now;
          to = [for (final o in names) o._aim];
        }
        for (final (i, o) in names.indexed) {
          o._aim = was[i];
        }
      }
      if (to == null) continue;
      for (final (i, o) in names.indexed) {
        o._aim = to[i];
      }
      return true;
    }
    return false;
  }

  /// Lets each name look for a better place round its planet.
  void _choose(
    List<NamePlace> names,
    List<(NamePlace, double)> discs,
    (double, double, double)? star,
    double top,
    double low, {
    required int turns,
    NamePlace? also,
    int? only,
  }) {
    final beside = also == null ? names : [...names, also];
    for (var t = 0; t < turns; t++) {
      var moved = false;
      for (final (i, n) in names.indexed) {
        // three a frame, in turn: nothing here is in a hurry
        if (only != null && n._placed && (i - only * 3) % names.length > 2) {
          continue;
        }
        final now = n._placed
            ? _worst(n, n._to, n._offTo, beside, discs, star, top, low)
            : double.infinity;
        // nothing much better than right below and touching nothing
        if (now < 6) continue;
        // off the rim only when no place at it is free
        final at0 = [
          for (final p in _spots(n, 0))
            (p, _worst(n, p.$1, p.$2, beside, discs, star, top, low)),
        ];
        final rim = at0.fold(double.infinity, (a, p) => math.min(a, p.$2)) < 16;
        var best = now, at = n._aim;
        for (final (p, c)
            in rim
                ? at0
                : at0.followedBy(
                    _spots(n, 1)
                        .followedBy(_spots(n, 2))
                        .map(
                          (p) => (
                            p,
                            _worst(
                              n,
                              p.$1,
                              p.$2,
                              beside,
                              discs,
                              star,
                              top,
                              low,
                            ),
                          ),
                        ),
                  )) {
          if (c < best) {
            best = c;
            at = p;
          }
        }
        // a little better is not worth moving for
        if (best > now - 9) continue;
        n._aim = at;
        moved = true;
        if (!n._placed) {
          n._placed = true;
          n._u = n._to;
          n._off = n._offTo;
          n._pace = 0;
        }
      }
      if (!moved) break;
    }
  }

  /// The room between two boxes; below 0 where they lie over each other.
  static double _near(Rect a, Rect b) => math.max(
    math.max(a.left - b.right, b.left - a.right),
    math.max(a.top - b.bottom, b.top - a.bottom),
  );

  static double _down(NamePlace n, Tag t) =>
      t.key == Tag.star ? t.y : t.y + (t.above ? 19 - n.halfH : n.halfH - 19);
  static double _within(NamePlace n, double x, double w, [double edge = 4]) =>
      (n.halfW + edge) * 2 >= w
      ? w / 2
      : x.clamp(n.halfW + edge, w - n.halfW - edge);

  static double _across(NamePlace a, NamePlace b) =>
      a.halfW + b.halfW - 4 - (a.homeX + a._dx - b.homeX - b._dx).abs();
  static double _high(NamePlace a, NamePlace b) =>
      a.halfH + b.halfH - 2 - (a.homeY + a._dy - b.homeY - b._dy).abs();
  static bool _overlaps(NamePlace a, NamePlace b, double m) =>
      _across(a, b) > m && _high(a, b) > m;

  /// Moves two names that touch apart, the lower ranked one more.
  static void _part(NamePlace a, NamePlace b) {
    // those round a planet find their own place
    if (a._hidden || b._hidden || b._ring != null) return;
    // the belt's name goes to another part of the belt, and is not pushed off it
    if (a._ring != null && b.key == Tag.smaller) return;
    final stands = a._ring != null;
    final x = _across(a, b), y = _high(a, b);
    if (x <= 0 || y <= 0) return;
    if (x < y) {
      final s = b.homeX + b._dx - a.homeX - a._dx < 0 ? -(x + .5) : x + .5;
      if (!stands) a._dx -= s * .35;
      b._dx += s * (stands ? 1 : .65);
    } else {
      final s = b.homeY + b._dy - a.homeY - a._dy < 0 ? -(y + .5) : y + .5;
      if (!stands) a._dy -= s * .35;
      b._dy += s * (stands ? 1 : .65);
    }
    for (final n in [a, b]) {
      final reach = n.halfH / 19;
      // it cannot step off the screen, so its neighbour has to give way more
      n._dx =
          _within(n, n.homeX + n._dx.clamp(-34 * reach, 34 * reach), n._right) -
          n.homeX;
      n._dy = n._dy.clamp(-40 * reach, 40 * reach);
    }
  }

  /// The name under a finger, if any.
  String? hit(Offset p) {
    for (final n in _live) {
      if (n.showing &&
          n.opacity > .3 &&
          (n.at.dx - p.dx).abs() < math.max(24, n.halfW) &&
          (n.at.dy - p.dy).abs() < math.max(24, n.halfH)) {
        return n.key;
      }
    }
    return null;
  }
}
