import 'dart:math' as math;

import 'dart:ui' show Offset;

import 'package:flutter/foundation.dart';

import 'planets_art.dart';
import 'planets_data.dart';

const tau = math.pi * 2;
const _golden = 2.39996;

/// The kind of world on each of the nine orbits.
const _kinds = [0, 3, 1, 2, 4, 0, 5, 6, 2];

/// How far each is turned aside, in degrees, while a burst throws it off, so
/// that the nine land evenly round the hole and leave each other's names room.
const _asideBy = [-14.7, 9.3, -6.9, 16.8, .3, -16.1, 7.2, -9.5, 13.8];

/// How far each moves along its orbit round a black hole, in degrees: the
/// hole takes up the middle, so the nine stand evenly round it.
const _evenBy = [-10, 12.5, -5, 17.5, 0, -17.5, 5, -12.6, 10];

/// The black hole's own radius, and the shadow it throws on what is behind it.
const holeSize = .34, holeShadow = holeSize * 2.6;

/// The lens: how large a thing one unit away is, on a scene 390 wide.
final double _lens = 342 / math.tan(.3245);

double ease(double x) =>
    x <= 0 ? 0 : (x >= 1 ? 1 : x * x * x * (x * (x * 6 - 15) + 10));
double outq(double x) =>
    x <= 0 ? 0 : (x >= 1 ? 1 : 1 - math.pow(1 - x, 4).toDouble());
double mix(double a, double b, double k) => a + (b - a) * k;

/// The same number between 0 and 1 for the same [i], every time.
double rnd(int i) => i < _rnd.length ? _rnd[i] : _rndOf(i);
double _rndOf(int i) {
  final x = math.sin(i * 127.1 + 11.7) * 43758.5453;
  return x - x.floorToDouble();
}

final Float64List _rnd = Float64List.fromList([
  for (var i = 0; i < 8000; i++) _rndOf(i),
]);

/// A point or direction in the scene.
@immutable
class V3 {
  const V3(this.x, this.y, this.z);
  final double x, y, z;
  V3 operator +(V3 o) => V3(x + o.x, y + o.y, z + o.z);
  V3 operator -(V3 o) => V3(x - o.x, y - o.y, z - o.z);
  V3 operator *(double k) => V3(x * k, y * k, z * k);
  double dot(V3 o) => x * o.x + y * o.y + z * o.z;
  double get length => math.sqrt(dot(this));
  V3 get unit => this * (1 / math.max(length, 1e-9));
  V3 cross(V3 o) => V3(y * o.z - z * o.y, z * o.x - x * o.z, x * o.y - y * o.x);
  static const zero = V3(0, 0, 0);
}

/// The black hole's disk: its axis and two directions in it.
final V3 diskN = const V3(.16, 1, .10).unit,
    diskU = diskN.cross(const V3(0, 0, 1)).unit,
    diskW = diskN.cross(diskU);

class Quat {
  const Quat(this.x, this.y, this.z, this.w);
  factory Quat.axis(double x, double y, double z, double a) {
    final s = math.sin(a / 2);
    return Quat(x * s, y * s, z * s, math.cos(a / 2));
  }
  final double x, y, z, w;
  Quat operator *(Quat b) => Quat(
    w * b.x + x * b.w + y * b.z - z * b.y,
    w * b.y - x * b.z + y * b.w + z * b.x,
    w * b.z + x * b.y - y * b.x + z * b.w,
    w * b.w - x * b.x - y * b.y - z * b.z,
  );
  Quat get back => Quat(-x, -y, -z, w);
  Quat get unit {
    final l = math.sqrt(x * x + y * y + z * z + w * w);
    return Quat(x / l, y / l, z / l, w / l);
  }

  /// Part of the way from here to [to], the short way round.
  Quat towards(Quat to, double e) {
    final s = x * to.x + y * to.y + z * to.z + w * to.w < 0 ? -1.0 : 1.0;
    return Quat(
      x + (to.x * s - x) * e,
      y + (to.y * s - y) * e,
      z + (to.z * s - z) * e,
      w + (to.w * s - w) * e,
    );
  }

  /// The turn that puts direction [a] where [b] is and keeps the scene upright.
  static Quat aim(V3 a, V3 b) {
    List<V3> frame(V3 v) {
      final f = v.unit, up = (const V3(0, 1, 0) - f * f.y).unit;
      return [f, up, f.cross(up)];
    }

    final e = frame(a), f = frame(b);
    double at(double Function(V3) r, double Function(V3) c) =>
        r(f[0]) * c(e[0]) + r(f[1]) * c(e[1]) + r(f[2]) * c(e[2]);
    double x(V3 v) => v.x;
    double y(V3 v) => v.y;
    double z(V3 v) => v.z;
    final m00 = at(x, x), m11 = at(y, y), m22 = at(z, z), tr = m00 + m11 + m22;
    if (tr > 0) {
      final s = math.sqrt(tr + 1) * 2;
      return Quat(
        (at(z, y) - at(y, z)) / s,
        (at(x, z) - at(z, x)) / s,
        (at(y, x) - at(x, y)) / s,
        s / 4,
      );
    }
    if (m00 > m11 && m00 > m22) {
      final s = math.sqrt(1 + m00 - m11 - m22) * 2;
      return Quat(
        s / 4,
        (at(x, y) + at(y, x)) / s,
        (at(x, z) + at(z, x)) / s,
        (at(z, y) - at(y, z)) / s,
      );
    }
    if (m11 > m22) {
      final s = math.sqrt(1 + m11 - m22 - m00) * 2;
      return Quat(
        (at(y, x) + at(x, y)) / s,
        s / 4,
        (at(y, z) + at(z, y)) / s,
        (at(x, z) - at(z, x)) / s,
      );
    }
    final s = math.sqrt(1 + m22 - m00 - m11) * 2;
    return Quat(
      (at(z, x) + at(x, z)) / s,
      (at(z, y) + at(y, z)) / s,
      s / 4,
      (at(y, x) - at(x, y)) / s,
    );
  }
}

/// How steeply the month is looked down on. From lower the orbits lie flat
/// and the names pile up on each other; from straight above there would be no
/// depth left.
const kLean = 1.08;
final Quat _start = Quat.axis(1, 0, 0, kLean) * Quat.axis(0, 0, 1, .10);

/// The same below zero. From as high as that the black hole is a flat ring;
/// from here its far side is seen bent round it, above and below.
const kHoleLean = .70;

/// From how high it is seen while a burst has the planets thrown about.
const _awayLean = .88;

/// How much more openly than the disk the ring of the planets is seen: with
/// this it looks as it does round a star, and none hides behind the disk.
const kRingLean = .38;

List<double> _light(PlanetCategory c) => [
  for (final v in [c.color.r, c.color.g, c.color.b])
    math.pow(v, 1.5).toDouble(),
];

/// One of the nine biggest categories.
class Planet {
  Planet(this.cat, this.slot);
  PlanetCategory cat;
  final int slot;
  late final List<double> rgb = _light(cat);
  late final WorldLook look = lookOf(cat, slot);

  /// The noise rounds differently on different graphics chips, so a world is
  /// not the same everywhere. With the web page's seed the last ocean was
  /// mostly land on one and nearly all sea on another; this one has both on
  /// each it was tried on.
  static WorldLook lookOf(PlanetCategory c, int slot) {
    final w = c.world ?? slot;
    return WorldLook(_kinds[w], w == 8 ? 7.4 : seedOf(w), c.color);
  }

  static double seedOf(int slot) => slot * 3.7 + 1;

  /// What it stands at now, on its way to the amount it should show.
  double amount = 0;

  /// 0 when it has just appeared, 1 when it is all there.
  double grown = 0;
  V3 at = V3.zero;
  double r = 0, angle = 0, orbit = 0;

  /// How far it has stepped aside for something visited, and how small it is
  /// while it does.
  V3 aside = V3.zero;
  double shrunk = 1;
  V3? thrownFrom;
  double thrownAngle = 0;
  late final double tilt = (rnd(slot + 3) - .5) * .34;

  /// How far its orbit is tilted now.
  double lean = 0;
}

/// A smaller category: its own stretch of the belt.
class Stretch {
  Stretch(this.cat, this.kind, this.from, this.width);
  PlanetCategory cat;

  /// 0 ice, 1 small stars, 2 meteors, 3 pebbles, 4 rocks.
  final int kind;
  final double from, width;
  late final List<double> rgb = _light(cat);
  double amount = 0, grown = 0;
  V3 middle = V3.zero;

  /// 0 in the belt, 1 gathered into a swarm because it is visited.
  double gathered = 0;

  /// Where each of its [Rock]s is in the swarm, by [Rock.nth]. The swarm turns
  /// as one and no two touch: where they did, one leapt in front of the other.
  List<V3>? swarm;

  /// How large the close-up takes it to be: its payments circle outside it.
  double size = .40;

  static const _bob = .008;

  void spread(List<Rock> rocks) {
    final n = rocks.length;
    final x = Float64List(n), y = Float64List(n), z = Float64List(n);
    for (final (i, r) in rocks.indexed) {
      final side = rnd(r.id + 11) * 2 - 1,
          a = rnd(r.id + 13) * tau,
          out = .10 + .46 * math.sqrt(rnd(r.id + 19)),
          s = math.sqrt(1 - side * side) * out;
      x[i] = math.cos(a) * s;
      y[i] = side * out * .8;
      z[i] = math.sin(a) * s;
    }
    final reach = Float64List.fromList([for (final r in rocks) r.reach]);
    for (var pass = 0, touch = true; touch && pass < 60; pass++) {
      touch = false;
      for (var i = 0; i < n; i++) {
        for (var j = i + 1; j < n; j++) {
          final need = reach[i] + reach[j] + _bob * 3,
              dx = x[j] - x[i],
              dy = y[j] - y[i],
              dz = z[j] - z[i],
              d2 = dx * dx + dy * dy + dz * dz;
          if (d2 >= need * need) continue;
          touch = true;
          final d = math.max(math.sqrt(d2), 1e-6), k = (need - d) * .52 / d;
          x[i] -= dx * k;
          y[i] -= dy * k;
          z[i] -= dz * k;
          x[j] += dx * k;
          y[j] += dy * k;
          z[j] += dz * k;
        }
      }
    }
    swarm = [for (var i = 0; i < n; i++) V3(x[i], y[i], z[i])];
    for (final (i, p) in swarm!.indexed) {
      size = math.max(size, (p.length + reach[i] + _bob) / 1.45);
    }
  }
}

/// One object in the belt, for every so many rupees.
class Rock {
  Rock(this.of, this.nth, this.id, int n)
    : angle0 = of.from + (nth + rnd(id)) / n * of.width,
      radius = 3.34 + (rnd(id + 300) - .5) * .34,
      height = (rnd(id + 600) - .5) * .22,
      size =
          (of.kind == 3 ? .022 : (of.kind == 0 ? .034 : .036)) +
          rnd(id + 900) * (of.kind == 3 ? .014 : .045),
      thrown = .5 + rnd(id + 7) * 1.3,
      seed = (id * 1.37 + .1) % 900,
      twinkle = rnd(id),
      spark = rnd(id + 5);
  final Stretch of;
  final int nth, id;
  final double angle0, radius, height, size, thrown, seed, twinkle, spark;
  double x = 0, y = 0, z = 0, angle = 0, shown = 0;

  // how much larger or smaller it is in the swarm
  late final double _swell = .55 + 1.5 * math.pow(rnd(id + 23), 2.5);

  /// Its size now, before the distance.
  double get wide => size * mix(1, _swell, ease(of.gathered));

  /// How far it reaches in the swarm, its corners too: a crystal is long.
  double get reach => size * _swell * (of.kind == 0 ? 1.7 : 1.2);
}

class Moon {
  Moon(this.payment, this.at, this.r, this.nth);
  final PlanetPayment payment;
  final V3 at;
  final double r;
  final int nth;
}

class Comet {
  Comet(this.bill, this.nth, double largest)
    : height = .75 - (nth % 4) * .5,
      angle0 = .6 + nth * 1.9,
      share = math.sqrt(
        ((bill.amount ?? largest * .3) / math.max(largest, 1)).clamp(0.0, 1.0),
      );
  final PlanetBill bill;
  final int nth;

  /// How large its bill is beside the largest one, 0 to 1.
  final double height, angle0, share;
  V3 at = V3.zero;

  /// Days left on the day that is shown.
  double days = 0;

  /// 1 when it is overdue: it has turned from ice blue to amber.
  double get warm => (-days).clamp(0.0, 1.0);

  /// 0 far off, 1 visited.
  double near = 0;

  /// The heart of ice in its light.
  double get r => (.030 + .030 * share) * (1 + .7 * ease(near)) * clear;
  double clear = 1;
}

/// Money on its way from the star to its category.
class Flight {
  Flight(this.id, this.since);
  final String id;
  final double since;
}

/// Where a name wants to be this frame. [key] is a category's id after 'c:',
/// a bill's after 'b:', a moon's number after 'p:', [smaller] or [star].
class Tag {
  Tag(
    this.key,
    this.x,
    this.y,
    this.rank,
    this.shown, {
    this.above = false,
    this.ring,
  });
  final String key;
  final double x, y;

  /// Who keeps its place when two names meet: the higher one. It never
  /// depends on where things are, so names do not take turns.
  final double rank;
  final double shown;

  /// Whether it stands above its place. A taller name grows away from it.
  final bool above;

  /// How large the thing at [x], [y] is, for a name that may stand anywhere
  /// round it. Null: the name stands at [x], [y] itself.
  final double? ring;
  static const smaller = '*', star = 'star';
}

/// The month as a solar system. Knows where everything is at any moment; it
/// draws nothing itself.
class PlanetsScene extends ChangeNotifier {
  PlanetsScene(PlanetsMonth month, {bool burst = false, this.still = false})
    : _month = month {
    _begin(month, burst);
  }

  /// Goes up when the list of names has to be built again.
  final names = ValueNotifier(0);

  /// Called once, when the star has burst.
  VoidCallback? onBurst;

  /// Called once, when the planets thrown off by a burst are back in orbit.
  VoidCallback? onGathered;
  bool _back = false;

  /// Called with the worlds the next month needs, as soon as it is known.
  void Function(Set<WorldLook> looks)? onLooks;
  bool Function(Iterable<WorldLook> looks) artReady = (_) => true;

  /// No motion: every step lands where things come to rest.
  bool still;

  PlanetsMonth _month;
  PlanetsMonth get month => _month;
  PlanetsMonth? _next;
  bool _nextBurst = false;
  bool get below => _month.balance < 0;

  List<Planet> planets = [];
  List<Stretch> belt = [];
  List<Rock> rocks = [];
  List<Comet> comets = [];
  List<Moon> moons = const [];
  List<Flight> flights = [];
  final _slots = <String, int>{};
  double largest = 1, total = 0, _unit = 10;

  double time = 0, _from = 0, _phase = 0, _day = 1;
  double _homeAt = -9, _leapAt = -1, _boom = -1, _heal = 0, _hole = 0;
  bool _bursting = false,
      _told = false,
      _byHand = false,
      _jumped = false,
      _dayMoved = false,
      _visited = false,
      _lookedUp = false;

  /// When a finger last turned it, and when it set off home after that.
  double _hand = -9, _letGo = -9;

  Quat q = _start;

  /// Where the camera comes back to: the star and the black hole have an
  /// angle each.
  /// While the burst has the planets thrown about it stays higher, and goes
  /// down as they come home.
  Quat get _home => blown || (below && !_bursting)
      ? Quat.axis(1, 0, 0, mix(kHoleLean, _awayLean, ease(gone))) *
            Quat.axis(0, 0, 1, .10)
      : _start;

  /// How the phone is held against how it was, -1 to 1 each way. It turns the
  /// view by up to seven degrees and moves nothing in the scene.
  Offset tilt = Offset.zero;
  double _tiltX = 0, _tiltY = 0;
  static const _tiltMost = .12;

  double spinX = 0, spinY = 0, zoom = 1, _nearZoom = 1, _nearZoomTo = 1;
  bool held = false;

  /// Turns by itself, slowly. Off only in tests.
  bool drifts = true;

  /// What is visited: a category's id, [billKey] of a bill, [Tag.smaller] for
  /// the whole belt, or null.
  String? get focus => _focus;
  set focus(String? id) {
    if (id != _focus) _turned = time;
    _focus = id;
  }

  String? _focus, _seen;

  /// When the focus last changed. The camera sets off gently from there.
  double _turned = -9;
  static String billKey(String id) => 'bill:$id';
  double close = 0, beltClose = 0, _closeR = .3, _hop = 0;
  V3 _target = V3.zero;

  // what this moment looks like
  V3 rt = const V3(1, 0, 0),
      up = const V3(0, 1, 0),
      fw = const V3(0, 0, 1),
      eyeAt = V3.zero;
  double far = 20,
      starR = 0,
      starR0 = .8,
      since = 0,
      age = -1,
      flash = 0,
      intro = 0,
      rush = 0,
      leap = 0,
      gone = 0,
      opened = 0;
  bool blown = false, ember = false;
  double get hole => _hole;

  /// The light of arriving in another month.
  double get arrival => _jumped ? .45 * math.exp(-opened * 6) : 0;
  bool get leaping => _leapAt >= 0;

  // ---- what is shown ----

  static List<(PlanetCategory, int)> _biggest(List<PlanetCategory> c) {
    final order =
        [
          for (var i = 0; i < c.length; i++)
            if (c[i].amount > 0) i,
        ]..sort((a, b) {
          final d = c[b].amount.compareTo(c[a].amount);
          return d != 0 ? d : a - b;
        });
    return [for (final i in order.take(9).toList()..sort()) (c[i], i)];
  }

  /// A category keeps its orbit. One that moves up takes the orbit that was
  /// freed.
  static Map<String, int> _orbits(
    List<(PlanetCategory, int)> top,
    Map<String, int> had,
  ) {
    final free = {for (var i = 0; i < 9; i++) i}, out = <String, int>{};
    for (final (c, _) in top) {
      final s = had[c.id];
      if (s != null && free.remove(s)) out[c.id] = s;
    }
    for (final (c, i) in top) {
      if (!out.containsKey(c.id) && free.remove(i)) out[c.id] = i;
    }
    for (final (c, _) in top) {
      if (out.containsKey(c.id)) continue;
      final s = free.reduce(math.min);
      free.remove(s);
      out[c.id] = s;
    }
    return out;
  }

  /// The smaller categories of [m], the ones in the belt.
  static List<PlanetCategory> smallOf(PlanetsMonth m) {
    final top = {for (final (c, _) in _biggest(m.categories)) c.id};
    return [
      for (final c in m.categories)
        if (c.amount > 0 && !top.contains(c.id)) c,
    ];
  }

  /// The worlds a month needs. [had] is which orbits are taken already.
  static Set<WorldLook> looksFor(
    PlanetsMonth m, [
    Map<String, int> had = const {},
  ]) {
    final top = _biggest(m.categories), at = _orbits(top, had);
    return {for (final (c, _) in top) Planet.lookOf(c, at[c.id]!)};
  }

  /// Shows [next]. Another month is flown to; the same month's new amounts
  /// grow into place. [burst] is only read when the balance goes below zero.
  void show(PlanetsMonth next, {bool burst = false}) {
    if (_next != null || next.key != _month.key) {
      if (_leapAt >= 0 && next.key == _month.key) {
        // came straight back before leaving
        _next = null;
        _leapAt = -1;
        names.value++;
        return show(next, burst: burst);
      }
      _next = next;
      _nextBurst = burst;
      onLooks?.call(looksFor(next, _slots));
      if (still) {
        _arrive();
      } else if (_leapAt < 0) {
        _leapAt = time;
        focus = null;
        names.value++;
      }
      return;
    }
    final was = _month, whole = was.day == null && next.day == null;
    if (next.day != was.day) _dayMoved = true;
    final before = {for (final c in was.categories) c.id: c.amount};
    _month = next;
    _arrange();
    onLooks?.call({for (final p in planets) p.look});
    if (whole && !still) {
      for (final c in next.categories) {
        final b = before[c.id];
        if (b != null && c.amount > b + 1 && flights.length < 6) {
          flights.add(Flight(c.id, time));
        }
      }
    }
    if (was.balance >= 0 && next.balance < 0) {
      _bursting = burst;
      _told = _back = false;
      _homeAt = _letGo = time;
    } else if (was.balance < 0 && next.balance >= 0) {
      _begin(next, false); // money is back above zero, so the star is reborn
      _jumped = true;
      return;
    }
    if (still) settle();
    names.value++;
  }

  /// The thrown planets are back, by themselves or because nothing is thrown
  /// any more.
  void _returned() {
    if (!_told || _back) return;
    _back = true;
    onGathered?.call();
  }

  void _begin(PlanetsMonth m, bool burst) {
    _returned();
    _month = m;
    _from = time;
    if (time > 0) _homeAt = _letGo = time;
    _boom = _leapAt = -1;
    _heal = 0;
    _told = _back = _lookedUp = _byHand = _jumped = _dayMoved = false;
    _bursting = burst && m.balance < 0;
    blown = false;
    if (time == 0) q = _home;
    _hole = m.balance < 0 && !_bursting ? 1 : 0;
    _next = null;
    _day = m.day?.toDouble() ?? 1;
    focus = _seen = null;
    spinX = spinY = 0;
    flights = [];
    planets = [];
    belt = [];
    rocks = [];
    _arrange();
    for (final p in planets) {
      p.grown = 1;
    }
    for (final b in belt) {
      b.grown = 1;
    }
    if (still) settle();
    names.value++;
  }

  void _arrive() {
    _begin(_next!, _nextBurst);
    _jumped = true;
  }

  /// Matches the planets, the belt and the comets to the month.
  void _arrange() {
    final all = _month.categories,
        top = _biggest(all),
        orbits = _orbits(top, _slots);
    _slots
      ..clear()
      ..addAll(orbits);
    total = all.fold(0, (a, c) => a + math.max(0, c.amount));
    largest = top.fold(1, (a, c) => math.max(a, c.$1.amount));
    final had = {for (final p in planets) p.cat.id: p};
    planets = [
      for (final (c, _) in top)
        if (had[c.id] case final p?
            when p.slot == orbits[c.id] && p.look == Planet.lookOf(c, p.slot))
          p..cat = c
        else
          Planet(c, orbits[c.id]!),
    ];
    final small = [
      for (var i = 0; i < all.length; i++)
        if (all[i].amount > 0 && !orbits.containsKey(all[i].id)) (all[i], i),
    ];
    var same = small.length == belt.length;
    for (var i = 0; same && i < small.length; i++) {
      same =
          small[i].$1.id == belt[i].cat.id &&
          small[i].$1.amount == belt[i].cat.amount;
    }
    if (same) {
      for (var i = 0; i < small.length; i++) {
        belt[i].cat = small[i].$1;
      }
    } else {
      final hadB = {for (final b in belt) b.cat.id: b},
          sum = small.fold(0.0, (a, c) => a + c.$1.amount);
      _unit = 10;
      for (var i = 0; sum / _unit > 280; i++) {
        _unit *= const [2, 2.5, 2][i % 3];
      }
      var from = 0.0;
      belt = [];
      rocks = [];
      for (final (c, i) in small) {
        final w = c.amount / sum * tau,
            s = Stretch(c, i % 5, from, w * .92),
            n = math.max(1, (c.amount / _unit).round());
        if (hadB[c.id] case final b?) {
          s.amount = b.amount;
          s.grown = b.grown;
          s.gathered = b.gathered;
        }
        belt.add(s);
        for (var k = 0; k < n && rocks.length < 380; k++) {
          rocks.add(Rock(s, k, i * 97 + k, n));
        }
        from += w;
      }
    }
    final due = _month.bills.indexed.toList()
      ..sort((a, b) {
        final d = a.$2.daysLeft.compareTo(b.$2.daysLeft);
        return d != 0 ? d : a.$1 - b.$1;
      });
    final most = due.fold(0.0, (a, b) => math.max(a, b.$2.amount ?? 0)),
        hadC = {for (final c in comets) c.bill.id: c.near};
    comets = [
      for (var i = 0; i < due.length && i < 8; i++)
        Comet(due[i].$2, i, most)..near = hadC[due[i].$2.id] ?? 0,
    ];
    // what was visited may be gone: a paid bill, a deleted category, the last
    // of the smaller ones
    if (focus == Tag.smaller
        ? belt.isEmpty
        : focus != null && _spot(focus) == null) {
      focus = null;
    }
  }

  /// One past the last day there are amounts for: the whole month. Never
  /// before today, or the bills would stand farther away than they are.
  double get _lastDay => math.max(
    (_month.today ?? 1).toDouble(),
    1.0 +
        _month.categories.fold(0, (a, c) => math.max(a, c.byDay?.length ?? 0)),
  );

  /// What [c] had spent at [d], which may be part of the way through a day.
  double _spent(PlanetCategory c, double d) {
    final by = c.byDay;
    if (by == null || by.isEmpty) return c.amount;
    double at(int i) => i <= 0 ? 0 : (i > by.length ? c.amount : by[i - 1]);
    final i = d.floor();
    return mix(at(i), at(i + 1), d - i);
  }

  /// Whether something is under way that a rest would leave half done.
  bool get busy =>
      held ||
      leaping ||
      flights.isNotEmpty ||
      (_bursting && (_boom < 0 || gone > 0));

  // ---- a finger on it ----

  void turn(double dx, double dy) {
    q = Quat.axis(0, 1, 0, dx) * (Quat.axis(1, 0, 0, dy) * q);
    _byHand = true;
    _hand = time;
  }

  /// Two fingers only ever zoom: what is visited in a close-up, everything
  /// otherwise. More than 1 is farther away.
  void pinch(double by) {
    if (focus != null && focus != Tag.smaller) {
      _nearZoom = _nearZoomTo = (_nearZoom * by).clamp(.55, 1.9);
    } else {
      zoom = (zoom * by).clamp(.45, 1.7);
    }
    spinX = spinY = 0;
  }

  void visit(String? id) {
    if (leaping ||
        focus == id ||
        (id != null && id != Tag.smaller && _spot(id) == null)) {
      return;
    }
    focus = id;
    if (id != null) _nearZoomTo = 1;
    spinX = spinY = 0;
    _byHand = false;
    if (still) settle();
    names.value++;
  }

  /// Calls the thrown planets back into their orbits now.
  void gather() {
    if (_bursting && _boom >= 0) _heal = math.max(_heal, .001);
  }

  // ---- time ----

  /// Moves on to where everything comes to rest.
  void settle() {
    if (_next != null) {
      _begin(_next!, false);
      _jumped = false;
    }
    _returned();
    final was = still;
    still = true;
    if (time < 30) time = 30;
    _boom = -1;
    _bursting = false;
    _hole = below ? 1 : 0;
    _from = math.min(_from, time - 30);
    flights = [];
    _byHand = false;
    for (var i = 0; i < 3; i++) {
      step(.1, quiet: true);
    }
    still = was;
    notifyListeners();
  }

  void step(double dt, {bool quiet = false}) {
    if (!still) time += dt;
    if (_topTo case final to?) {
      top += (to - top) * (still ? 1 : 1 - math.exp(-dt * 6));
    }
    if (_bottomTo case final to?) {
      bottom += (to - bottom) * (still ? 1 : 1 - math.exp(-dt * 6));
    }
    if (leaping &&
        time - _leapAt > .85 &&
        (artReady(looksFor(_next!, _slots)) || time - _leapAt > 5)) {
      _arrive();
    }
    final t = time,
        k = still ? 1.0 : 1 - math.exp(-dt * 3),
        away = still ? 1.0 : mix(.04, 1, ease((t - _turned) / .7));
    opened = t - _from;
    intro = outq(opened / 3);
    leap = leaping ? ease((t - _leapAt) / .85) : 0;
    rush = still ? 0 : (leap > 0 ? leap : 1 - ease(opened / 1.15));
    final last = _lastDay;
    if (still) {
      _day = _month.day?.toDouble() ?? last;
    } else if (!_dayMoved && _month.day == null) {
      _day = 1 + (last - 1) * ease((opened - .3) / 2.8);
    } else {
      _day +=
          ((_month.day?.toDouble() ?? last) - _day) * (1 - math.exp(-dt * 7));
    }

    // the burst: collapse, flash, everything thrown off, then a black hole
    if (_bursting && _boom < 0 && opened > 3.4) {
      _boom = t;
      _byHand = false;
      if (focus != null) {
        focus = null;
        names.value++;
      }
    }
    age = _boom < 0 ? -1 : t - _boom;
    blown = age > 1.25;
    since = blown ? age - 1.25 : 0;
    if (blown && !_told) {
      _told = true;
      onBurst?.call();
    }
    if (_heal > 0 || since > 9) {
      _heal += (1 - _heal) * (1 - math.exp(-dt * 1.4));
    }
    gone = _bursting ? 1 - _heal : 0;
    if (gone < .001 && gone > 0) {
      gone = 0;
      if (!_back) _homeAt = t;
    }
    if (blown && gone == 0) _returned();
    ember = blown || (below && !_bursting);
    _hole = blown
        ? ease((since - .8) / 1.8)
        : (ember ? math.min(1, _hole + dt / 1.4) : 0);
    flash = blown ? math.exp(-since * 3.2) : 0;
    final shake = age > 0
        ? (age < 1.25 ? age * .05 : .16 * math.exp(-since * 1.8))
        : 0.0;

    // sizes
    final grow = still || (!_dayMoved && opened <= 4)
        ? 1.0
        : math.min(1.0, k * 1.6);
    var spent = 0.0;
    for (final p in planets) {
      final v = _spent(p.cat, _day);
      spent += v;
      p.amount += (v - p.amount) * grow;
      p.grown += (1 - p.grown) * k;
    }
    for (final b in belt) {
      final v = _spent(b.cat, _day);
      spent += v;
      b.amount += (v - b.amount) * grow;
      b.grown += (1 - b.grown) * k;
    }
    // the star is what is left of all the money the month began with
    final had = math.max(_month.balance, 0) + total,
        left = had <= 0 ? 0.0 : ((had - spent) / had).clamp(0.0, 1.0);
    final want = below ? .52 : (.98 * math.sqrt(left)).clamp(.42, .98);
    starR0 += (want - starR0) * (still || opened <= dt * 1.5 ? 1 : k);
    starR = ember
        ? 0
        : starR0 *
              (age >= 0
                  ? 1 - .78 * ease(age / 1.25) + .05 * math.sin(age * 40)
                  : 1) *
              intro;

    // turn it any way you like
    if (!held) {
      final f = math.exp(-dt * 1.5);
      spinX *= f;
      spinY *= f;
      q = Quat.axis(0, 1, 0, spinX * dt) * (Quat.axis(1, 0, 0, spinY * dt) * q);
      if (!still && drifts) {
        q = q * Quat.axis(0, 1, 0, dt * (close > .5 ? .02 : .05));
      }
    }
    // the camera finds the best light by itself, until a finger takes over
    if (focus != null) {
      _visited = true;
      _seen = focus;
    } else if (_visited) {
      _visited = _byHand = false;
      _homeAt = t;
    }
    if (focus == null && close < .02 && _seen != null) {
      _seen = null;
      names.value++;
    }
    if (held) _hand = t;
    // turned by hand it stays for a moment, and then comes back to the angle
    // the names are easy to read at, from whichever side it is seen now
    if (_byHand &&
        focus == null &&
        t - _hand > 1.6 &&
        spinX.abs() + spinY.abs() < .12) {
      _byHand = false;
      _homeAt = _letGo = t;
    }
    // the burst is seen from the side, what is left of it from above
    if (blown && since > 2.5 && !_lookedUp) {
      _lookedUp = true;
      _homeAt = _letGo = t;
    }
    if (!_byHand && !held) {
      Quat? to;
      var pace = 1.3;
      final p = _spot(focus);
      if (p != null) {
        to = Quat.aim(p.$1 * -1, const V3(-.88, .32, .10));
      } else if (focus == Tag.smaller) {
        // the whole belt, from above
        to = Quat.axis(1, 0, 0, .98) * Quat.axis(0, 1, 0, t * .04);
        pace = 1.6;
      } else if (blown && since < 2.5) {
        to =
            Quat.axis(1, 0, 0, .44) *
            (Quat.axis(0, 0, 1, .12) * Quat.axis(0, 1, 0, .6 + since * .05));
        pace = .7;
      } else if ((blown || age < 0) && (still || gone > 0 || t - _homeAt < 6)) {
        final n = _home.back * q;
        to = _home * Quat.axis(0, 1, 0, 2 * math.atan2(n.y, n.w));
        pace *= mix(.02, 1, ease((t - _letGo) / 1.2));
      }
      if (to != null) {
        q = q.towards(to, still ? 1 : (1 - math.exp(-dt * pace)) * away);
      }
    }
    q = q.unit;
    // two steps after another: a reading that jumps never shows as one
    final f = still ? 0.0 : 1 - math.exp(-dt * 4);
    _tiltX += (tilt.dx.clamp(-1, 1) * _tiltMost - _tiltX) * f;
    _tiltY += (tilt.dy.clamp(-1, 1) * _tiltMost - _tiltY) * f;
    if (still) _tiltX = _tiltY = 0;
    final seen = _tiltX == 0 && _tiltY == 0
        ? q
        : (Quat.axis(0, 1, 0, _tiltX) * (Quat.axis(1, 0, 0, _tiltY) * q)).unit;
    final (x, y, z, w) = (seen.x, seen.y, seen.z, seen.w);
    rt = V3(1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w));
    up = V3(2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w));
    fw = V3(2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y));

    _place(dt, t, k * away);
    _camera(k * away, shake, t);
    _placeRocks(t);
    _placeMoons(t);
    if (!quiet) notifyListeners();
  }

  Planet? _planet(String? id) {
    for (final p in planets) {
      if (p.cat.id == id) return p;
    }
    return null;
  }

  Stretch? _stretch(String? id) {
    for (final b in belt) {
      if (b.cat.id == id) return b;
    }
    return null;
  }

  /// Where a category is and how large, for money flying to it.
  (V3, double, List<double>)? place(String id) {
    final p = _planet(id), b = p == null ? _stretch(id) : null;
    return p != null
        ? (p.at, p.r, p.rgb)
        : (b != null ? (b.middle, .16, b.rgb) : null);
  }

  /// [b] with its swarm, made when it is first asked for.
  Stretch _swarmOf(Stretch b) {
    if (b.swarm == null) {
      b.spread([
        for (final r in rocks)
          if (r.of == b) r,
      ]);
    }
    return b;
  }

  /// Where something that can be visited is, and how large the close-up takes
  /// it to be.
  (V3, double)? _spot(String? id) {
    if (id == null) return null;
    final p = _planet(id);
    if (p != null) return (p.at, p.r);
    final b = _stretch(id);
    if (b != null) return (b.middle, _swarmOf(b).size);
    for (final c in comets) {
      if (!below && billKey(c.bill.id) == id) return (c.at, .17);
    }
    return null;
  }

  /// The category being visited, or being left: its payments are the moons.
  PlanetCategory? get visited =>
      _planet(focus ?? _seen)?.cat ?? _stretch(focus ?? _seen)?.cat;

  // Round a black hole the planets and the belt keep to a ring of their own,
  // tipped towards the eye: what is on the far side stands clear above the
  // disk, which itself is seen from lower down. The ring turns after the
  // camera, but not while something is visited: the camera then follows what
  // is on the ring.
  double _tipSide = 0, _tipUp = 0, _tipOn = 0;
  (double, double, double, double) _tip = (1, 0, 1, 0);

  void _placeRing(double dt) {
    if (focus == null || focus == Tag.smaller) {
      final e = still || _tipOn == 0 ? 1.0 : 1 - math.exp(-dt * 3);
      var d = math.atan2(rt.z, rt.x) - _tipSide;
      d -= (d / tau).roundToDouble() * tau;
      _tipSide += d * e;
      // from right above or level with the disk there is nothing to clear
      _tipUp +=
          (2 * fw.y * math.sqrt(math.max(0, 1 - fw.y * fw.y)) - _tipUp) * e;
    }
    _tipOn = _hole;
    final a = kRingLean * _tipUp * _hole * (1 - ease(beltClose));
    _tip = (math.cos(_tipSide), math.sin(_tipSide), math.cos(a), math.sin(a));
  }

  /// Where something on the ring at [v] really is.
  V3 tipped(V3 v) {
    final (c, s, co, si) = _tip;
    if (si == 0) return v;
    final x = v.x * c + v.z * s,
        z = v.z * c - v.x * s,
        y = v.y * co - z * si,
        n = z * co + v.y * si;
    return V3(x * c - n * s, y, x * s + n * c);
  }

  void _place(double dt, double t, double k) {
    _placeRing(dt);
    // one shared turn, so planets never collide
    if (!still) _phase += dt * mix(.11, .0385, _hole);
    // a black hole's disk reaches as far as the middle orbits do, so they all
    // move out past its edge
    final out = _hole * (1 - ease(gone));
    for (final p in planets) {
      final i = p.slot;
      p.orbit = mix(1.36 + i * .205, 2.60 + i * .088, out);
      p.lean = p.tilt * mix(1, .3, out);
      p.angle =
          i * _golden +
          _phase +
          (1 - intro) * -4 +
          _evenBy[i] * out * math.pi / 180;
      final a = p.angle,
          r = p.orbit,
          orb = V3(
            math.cos(a) * r,
            math.sin(a + i) * r * p.lean,
            math.sin(a) * r,
          );
      if (blown) {
        if (p.thrownFrom == null) {
          p.thrownFrom = orb;
          p.thrownAngle = a;
        }
        // thrown out of orbit, but never out of sight
        final c = math.cos(p.thrownAngle),
            s = math.sin(p.thrownAngle),
            f = 2.5 * (1 - math.exp(-since * .7)),
            sway = t * .25 + i * 2;
        final w =
            p.thrownFrom! +
            V3(c * .62 - s * .55, (rnd(i + 20) - .5) * 1.5, s * .62 + c * .55) *
                f +
            V3(math.sin(sway), math.sin(sway + 1), math.sin(sway + 2)) * .05;
        final l = w.length,
            m = l > 3.1 ? 3.1 + (l - 3.1) * .35 : l,
            e = ease(gone),
            g = _asideBy[i] * math.pi / 180 * (1 - math.exp(-since * .7)),
            cg = math.cos(g),
            sg = math.sin(g);
        p.at = tipped(
          orb * (1 - e) +
              V3(w.x * cg - w.z * sg, w.y, w.x * sg + w.z * cg) * (m / l * e),
        );
      } else {
        p.at = tipped(age >= 0 ? orb * (1 - .10 * ease(age / 1.25)) : orb);
      }
      p.r =
          (math.sqrt(math.max(0, p.amount) / largest) * .41 + .04) *
          math.min(1, intro * 1.2) *
          p.grown;
    }
    for (final b in belt) {
      final m = b.from + b.width * .5 + t * .06;
      b.middle = tipped(V3(math.cos(m) * 3.34, 0, math.sin(m) * 3.34));
      b.gathered += ((b.cat.id == focus ? 1 : 0) - b.gathered) * k;
    }
    final today = _month.today;
    for (final c in comets) {
      // the sooner one is due, the nearer it is, on the day that is shown
      c.days =
          c.bill.daysLeft + (today == null ? 0.0 : math.max(0.0, today - _day));
      final a = c.angle0 + t * .03, r = 3.9 + c.days.clamp(0, 7) * .16;
      c.at = V3(math.cos(a) * r, c.height, math.sin(a) * r);
      c.near += ((billKey(c.bill.id) == focus ? 1 : 0) - c.near) * k;
    }
    final v = _spot(focus ?? _seen),
        e = ease(close),
        me = focus ?? _seen,
        swift = math.min(1.0, k * 1.5);
    for (final p in planets) {
      // the others make room for what you visit. Each moves there at its own
      // ease, so going from one to the next moves nothing at once
      var to = V3.zero, small = 1.0;
      if (v != null && e > .002 && p.cat.id != me) {
        to = (p.at - v.$1).unit * (2.4 * e);
        small = 1 - .35 * e;
      }
      p.aside = p.aside + (to - p.aside) * swift;
      p.shrunk += (small - p.shrunk) * swift;
      p.at = p.at + p.aside;
      p.r *= p.shrunk * _clear(p.at);
    }
    for (final c in comets) {
      c.clear = _clear(c.at);
    }
    flights.removeWhere((f) => t - f.since > 2.8);
  }

  /// 0 for what would pass right in front of the lens: it is not there. From
  /// outside, everything is far enough away to be 1.
  double _clear(V3 at) =>
      (((far - (at - eyeAt).dot(fw)) / far - .25) / .20).clamp(0.0, 1.0);

  void _camera(double k, double shake, double t) {
    final p = _spot(focus);
    // before the visit has begun its size can change at once: it does not count yet
    if (p != null) _closeR += (p.$2 - _closeR) * mix(1, k, ease(close * 4));
    _nearZoom += (_nearZoomTo - _nearZoom) * mix(1, k, ease(close * 4));
    close += ((p != null ? 1 : 0) - close) * k;
    beltClose += ((focus == Tag.smaller ? 1 : 0) - beltClose) * k;
    final goal = p?.$1 ?? V3.zero;
    _target = _target + (goal - _target) * math.min(1, k * 1.7);
    // from one place straight to another it pulls back while it travels, so
    // that it does not skim past what lies between
    _hop +=
        ((p == null ? 0 : (goal - _target).length * 2.2) - _hop) *
        math.min(1, k * 2.4);
    far =
        mix(
              mix(62, 19.4, intro) * zoom,
              (_closeR * 7.6 + 1) * _nearZoom + _hop,
              ease(close),
            ) *
            (1 - .62 * leap) +
        (blown ? 1.6 * ease(gone) * outq(since / 2) : 0) -
        beltClose * .9;
    eyeAt =
        _target +
        rt * (math.sin(t * 61) * shake) +
        up * (math.cos(t * 53) * shake);
  }

  void _placeRocks(double t) {
    final m0 = project(V3.zero), glare = starR * lens / m0.$3;
    final e = ease(close),
        thrown = blown ? (1 - math.exp(-since * .6)) * ease(gone) : 0.0;
    for (final r in rocks) {
      // the next one grows in while the money for it comes
      final part = r.nth == 0
          ? 1.0
          : (r.of.amount / _unit - r.nth + .5).clamp(0.0, 1.0);
      if (r.of.amount <= .5 || part == 0) {
        r.shown = 0;
        continue;
      }
      final a = r.angle = r.angle0 + t * .06, out = 1 + thrown * r.thrown;
      final at = tipped(
        V3(
          math.cos(a) * r.radius * out,
          r.height * out,
          math.sin(a) * r.radius * out,
        ),
      );
      r.x = at.x;
      r.y = at.y;
      r.z = at.z;
      final g = ease(r.of.gathered);
      if (g > 0) {
        // the stretch you visit gathers into a slowly turning swarm
        final m = r.of.middle,
            p = _swarmOf(r.of).swarm![r.nth],
            c = math.cos(t * .12),
            s = math.sin(t * .12),
            bob = math.sin(t * .5 + r.twinkle * tau) * Stretch._bob;
        r.x = mix(r.x, m.x + p.x * c - p.z * s, g);
        r.y = mix(r.y, m.y + p.y + bob, g);
        r.z = mix(r.z, m.z + p.x * s + p.z * c, g);
      }
      // close up, what floats between you and what you visit steps aside,
      // unless it is what you visit
      final w =
          far -
          ((r.x - eyeAt.x) * fw.x +
              (r.y - eyeAt.y) * fw.y +
              (r.z - eyeAt.z) * fw.z);
      final clear = close > .002
          ? mix(
              1,
              ((w - far * 1.05) / (far * .3)).clamp(0.0, 1.0),
              math.min(1, e * 3),
            )
          : 1.0;
      // beside the star its light turns them into plain white shapes
      var lost = 1.0;
      if (e > 0 && glare > 1) {
        final at = project(V3(r.x, r.y, r.z)),
            x = at.$1 - m0.$1,
            y = at.$2 - m0.$2;
        lost =
            1 -
            e *
                (1 - ease((math.sqrt(x * x + y * y) / glare - 1.45) / .6)) *
                (1 - math.min(1, r.of.gathered * 3));
      }
      r.shown =
          part *
          lost *
          r.of.grown *
          mix(clear, 1, math.min(1, r.of.gathered * 3)) *
          ((w / far - .25) / .20).clamp(0.0, 1.0);
    }
  }

  void _placeMoons(double t) {
    final c = visited, at = _spot(focus ?? _seen);
    if (c == null || at == null || close < .05) {
      moons = const [];
      return;
    }
    final pays = c.latest.take(4).toList(),
        most = pays.fold(largest * .3, (a, m) => math.max(a, m.amount.abs()));
    moons = [
      for (final (i, m) in pays.indexed) _moon(at.$1, at.$2, m, i, most, t),
    ];
  }

  Moon _moon(
    V3 at,
    double size,
    PlanetPayment m,
    int i,
    double most,
    double t,
  ) {
    final a = t * (.30 - i * .05) + i * 2.1 + .6, r = size * (1.62 + i * .20);
    return Moon(
      m,
      at +
          (rt * math.cos(a) +
                  fw * (math.sin(a) * .9) +
                  up * (math.sin(a) * -.42)) *
              r,
      size * (.075 + .085 * math.sqrt(m.amount.abs() / most)) * ease(close),
      i,
    );
  }

  /// Draws again without moving anything.
  void touch() => notifyListeners();

  // ---- on the screen ----

  double width = 390, height = 844, cx = 195, cy = 320, scale = 1;

  /// How much at the top and bottom something else covers.
  double top = 14, bottom = 179;
  double? _topTo, _bottomTo;

  /// More or less of it is covered now: the scene glides to its new place.
  void room(double top, double bottom) {
    _topTo = top;
    _bottomTo = bottom;
    if (!still) return;
    this.top = top;
    this.bottom = bottom;
  }

  /// Pixels a thing of size one has at distance one.
  double get lens => _lens * scale;

  void fit(double w, double h) {
    width = w;
    height = h;
    final room = math.max(80.0, h - top - bottom);
    scale = math.min(w, room * 390 / 470) / 390;
    cx = w / 2;
    cy = top + room * mix(.4715, .3671, math.max(close, beltClose).clamp(0, 1));
  }

  /// Screen place of [p]: x, y and distance from the eye.
  (double, double, double) project(V3 p) {
    final d = p - eyeAt, w = far - d.dot(fw);
    if (w < .05) return (-9999, -9999, .05);
    return (cx + d.dot(rt) * lens / w, cy - d.dot(up) * lens / w, w);
  }

  V3 view(V3 v) => V3(v.dot(rt), v.dot(up), v.dot(fw));

  /// Every name and how strongly it should show, [spot] saying which of the
  /// twelve places round the belt the smaller ones' name has now.
  List<Tag> tags(int spot) {
    final calm = still
        ? 1.0
        : ease((opened - 2.6) / .8) *
              (1 - leap) *
              (blown && gone > 0 ? ease((since - .9) / .8) : 1);
    // the others' names go early on the way in, before their places crowd at
    // the edge of the screen
    final open = 1 - ease(close * 2.5),
        s = project(V3.zero),
        out = [
          Tag(
            Tag.star,
            s.$1,
            s.$2,
            0,
            0,
            ring: (ember ? 2.1 * hole : starR) * lens / s.$3,
          ),
        ];
    void add(String key, V3 at, double off, double rank, double shown) {
      final c = project(at);
      out.add(
        Tag(
          key,
          c.$1,
          c.$2 + off,
          rank,
          c.$3 <= .05 ? 0 : shown,
          above: off < 0,
        ),
      );
    }

    final v = _planet(focus ?? _seen);
    if (moons.isNotEmpty) {
      // only a planet is solid enough to hide a moon's name
      final c = project(v?.at ?? V3.zero), r = (v?.r ?? 0) * lens / c.$3 * 1.02;
      for (final m in moons) {
        final a = project(m.at),
            dx = a.$1 - c.$1,
            dy = a.$2 - c.$2,
            behind = a.$3 > c.$3 && dx * dx + dy * dy < r * r;
        add(
          'p:${m.nth}',
          m.at,
          m.r * lens / a.$3 + 17,
          900.0 - m.nth,
          behind ? 0 : calm * ease((close - .75) / .2),
        );
      }
    }
    void round(
      String key,
      V3 at,
      double r,
      double rank,
      double shown, {
      bool above = false,
    }) {
      final c = project(at);
      out.add(
        Tag(
          key,
          c.$1,
          c.$2,
          rank,
          c.$3 <= .05 ? 0 : shown,
          above: above,
          ring: r * lens / c.$3,
        ),
      );
    }

    for (final p in planets) {
      round(
        'c:${p.cat.id}',
        p.at,
        p.r,
        500 + p.cat.amount / largest * 100 - p.slot * .001,
        beltClose > .3 ? 0 : calm * open,
      );
    }
    for (final (i, b) in belt.indexed) {
      add(
        'c:${b.cat.id}',
        b.middle,
        26,
        700 + b.cat.amount / largest * 100 - i * .001,
        calm * open * beltClose,
      );
    }
    for (final c in comets) {
      round(
        'b:${c.bill.id}',
        c.at,
        .08,
        50.0 - c.nth,
        below ? 0 : calm * open * (1 - beltClose),
        above: true,
      );
    }
    if (belt.isNotEmpty) {
      final a =
          -math.pi / 2 +
          const [
            .7,
            -.7,
            1.2,
            -1.2,
            .2,
            -.2,
            2.0,
            -2.0,
            2.6,
            -2.6,
            3.1,
            1.6,
          ][spot % 12];
      // along the belt itself, however steeply it is looked at
      final side = V3(rt.x, 0, rt.z).unit, near = V3(fw.x, 0, fw.z).unit;
      add(
        Tag.smaller,
        tipped((side * math.cos(a) - near * math.sin(a)) * 3.5),
        26,
        100,
        calm * open * (1 - beltClose),
      );
    }
    return out;
  }

  /// Whether the star or the black hole's shadow stands in front of all of a
  /// thing of size [r] at [at].
  bool behindStar(V3 at, double r) {
    final c = project(at), m = project(V3.zero);
    if (c.$3 <= m.$3 || m.$3 <= .05) return false;
    final body = (ember ? holeShadow * hole : starR * .985) * lens / m.$3;
    return math.sqrt(math.pow(c.$1 - m.$1, 2) + math.pow(c.$2 - m.$2, 2)) +
            r * lens / c.$3 <
        body;
  }

  /// Whether the star or a planet stands in front of all of it.
  bool _hidden(V3 at, double r) {
    if (behindStar(at, r)) return true;
    final c = project(at);
    for (final p in planets) {
      final f = project(p.at);
      if (f.$3 >= c.$3 || p.at == at) continue;
      if (math.sqrt(math.pow(c.$1 - f.$1, 2) + math.pow(c.$2 - f.$2, 2)) +
              r * lens / c.$3 <
          p.r * lens / f.$3 * .98) {
        return true;
      }
    }
    return false;
  }

  /// What a tap at [x], [y] means: a tag's key, or null for empty space. What
  /// cannot be seen cannot be tapped.
  String? hit(double x, double y) {
    String? best;
    var near = double.infinity;
    void look(String key, V3 at, double r, double least) {
      final c = project(at),
          dx = c.$1 - x,
          dy = c.$2 - y,
          d = math.sqrt(dx * dx + dy * dy);
      if (d < math.max(least, r * lens / c.$3 + 6) &&
          d < near &&
          (key == Tag.star || !_hidden(at, r))) {
        near = d;
        best = key;
      }
    }

    if (close > .6) {
      for (final m in moons) {
        look('p:${m.nth}', m.at, m.r, 24);
      }
      if (best != null) return best;
    }
    for (final p in planets) {
      if (p.r * lens / project(p.at).$3 > 1) {
        look('c:${p.cat.id}', p.at, p.r, 24);
      }
    }
    if (best != null) return best;
    for (final r in rocks) {
      if (r.shown > .1) {
        look(
          'c:${r.of.cat.id}',
          V3(r.x, r.y, r.z),
          r.of.gathered > .5 ? r.wide : 0,
          20,
        );
      }
    }
    if (!below) {
      for (final c in comets) {
        if (c.clear > .3 &&
            (focus == null || focus == Tag.smaller || c.near > .5)) {
          look('b:${c.bill.id}', c.at, c.r, 24);
        }
      }
    }
    if (best == null && focus == null) look(Tag.star, V3.zero, 0, 44 * scale);
    return best;
  }

  @override
  void dispose() {
    names.dispose();
    super.dispose();
  }
}
