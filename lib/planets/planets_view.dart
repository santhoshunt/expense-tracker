/// The month as a solar system that can be turned, zoomed and visited.
///
/// ## Using it
///
/// ```dart
/// PlanetsView(
///   month: PlanetsMonth(
///     key: '2026-12',            // another key flies to that month
///     balance: 72450,            // below zero: a black hole
///     categories: [...],         // in the app's own fixed order
///     bills: [...],              // comets, the soonest eight; none for a past month
///     day: null,                 // or the day the slider stands at
///     today: 24,                 // bills count their days from the shown day
///   ),
///   playBurst: true,             // read when the balance is or goes below zero
///   top: 8, bottom: 190,         // room other things cover
///   controller: planets,
///   onCloseUp: (id) => ...,      // something is visited, or null: left
///   onTapCategory: (id) => ...,  // the visited category was tapped again
///   onTapPayment: (categoryId, paymentId) => ...,
///   onTapBill: (id) => ...,      // the visited bill was tapped again
///   onTapBalance: () => ...,
///   onBurst: () => ...,          // the star has just burst: remember it played
///   onQuality: (level) => ...,   // remember it, and pass it as [quality]
/// )
/// ```
///
/// * The view draws space, names and amounts. The balance figure, the day
///   slider and a card for what is visited are the app's own, over it.
/// * What [PlanetsView.onCloseUp] reports is a category's id, large or small,
///   [PlanetsView.smaller] for the whole belt, or [PlanetsView.billKey] of a
///   bill, which [PlanetsView.billOf] turns back into the bill's id. A bill
///   that is paid, or a category that is deleted, while it is visited is left
///   by itself.
/// * Back while something is visited: ask [PlanetsController.closeUp], then call
///   [PlanetsController.leave].
/// * Painting the worlds takes a moment, shown as "Lighting the star". An app
///   that opens the view often can load a [PlanetArt] itself, pass it as [art]
///   and dispose it when the look is turned off. Without one the view paints
///   and disposes its own.
/// * With Remove animations on, or at [PlanetsQuality.still], nothing moves:
///   each change fades from one picture to the next.
///
/// ## Files
///
/// `planets_data.dart` is what the app hands over, `planets_scene.dart` where
/// everything is, `planets_paint.dart` how a frame is drawn, `planets_art.dart`
/// the shaders and painted pictures, `planets_names.dart` where names go and
/// `planets_pace.dart` the quality levels. The shaders are
/// `shaders/planets_*`; every `.frag` has to be listed in pubspec.yaml.
/// Nothing here depends on the app or on a package.
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';

import 'planets_art.dart';
import 'planets_data.dart';
import 'planets_names.dart';
import 'planets_pace.dart';
import 'planets_paint.dart';
import 'planets_scene.dart';

export 'planets_art.dart' show PlanetArt;
export 'planets_data.dart';
export 'planets_pace.dart' show PlanetsQuality;

/// Moves the camera from outside the view.
class PlanetsController {
  _PlanetsViewState? _view;

  /// The visited category, [PlanetsView.smaller] for the belt,
  /// [PlanetsView.billKey] of a bill, or null.
  String? get closeUp => _view?._scene?.focus;

  /// Flies to a category, to the belt with [PlanetsView.smaller], or to a bill
  /// with [PlanetsView.billKey].
  void visit(String id) => _view?._visit(id);

  /// Flies back out.
  void leave() => _view?._visit(null);

  /// After a burst, calls the thrown planets back into orbit now rather than
  /// a few seconds later.
  void gather() {
    _view?._wake();
    _view?._scene?.gather();
  }

  @visibleForTesting
  PlanetsScene? get debugScene => _view?._scene;
  @visibleForTesting
  NameBoard get debugNames => _view!._board;
  @visibleForTesting
  ScenePainter? get debugPainter => _view?._painter;
}

class PlanetsView extends StatefulWidget {
  const PlanetsView({
    super.key,
    required this.month,
    this.playBurst = false,
    this.top = 14,
    this.bottom = 179,
    this.quality = PlanetsQuality.full,
    this.stepsDown = true,
    this.reduceMotion,
    this.textScaler,
    this.formatAmount = planetRupees,
    this.controller,
    this.art,
    this.load,
    this.restAfter,
    this.tilt,
    this.onCloseUp,
    this.onTapCategory,
    this.onTapPayment,
    this.onTapBill,
    this.onTapBalance,
    this.onBurst,
    this.onGathered,
    this.onQuality,
    this.onFailed,
  });

  /// What [onCloseUp] and the controller call the belt of smaller categories.
  static const smaller = Tag.smaller;

  /// What [onCloseUp] and the controller call a bill, so that it is never
  /// taken for a category with the same id.
  static String billKey(String billId) => PlanetsScene.billKey(billId);

  /// The categories in the belt, in the month's own order.
  static List<PlanetCategory> smallOf(PlanetsMonth month) =>
      PlanetsScene.smallOf(month);

  /// The bill's id when [closeUp] is a bill, or null.
  static String? billOf(String? closeUp) =>
      closeUp != null && closeUp.startsWith(PlanetsScene.billKey(''))
      ? closeUp.substring(PlanetsScene.billKey('').length)
      : null;

  final PlanetsMonth month;

  /// Whether the star bursts when the balance is below zero, or is a black
  /// hole from the start.
  final bool playBurst;

  /// How much at the top and bottom is covered by something else. Names stay
  /// out of it.
  final double top, bottom;

  /// The level to start at. A new value later is taken over.
  final PlanetsQuality quality;

  /// Whether the view lowers its quality by itself on a phone that cannot
  /// keep up.
  final bool stepsDown;

  /// Null follows the phone's Remove animations setting.
  final bool? reduceMotion;

  /// Null follows the phone's text size.
  final TextScaler? textScaler;
  final String Function(double amount) formatAmount;
  final PlanetsController? controller;

  /// Pictures and shaders to use instead of its own. Not disposed here.
  final PlanetArt? art;

  /// Loads the pictures when there is no [art], for whoever keeps them for the
  /// next time and disposes them. Without it they are the view's own.
  final Future<PlanetArt> Function(
    Set<WorldLook> worlds,
    ValueChanged<PlanetArt> onShaders,
  )?
  load;

  /// Comes to rest when nobody has touched it and nothing has changed for this
  /// long; the next touch, visit or change wakes it. Null never rests.
  final Duration? restAfter;

  /// How the phone is tilted, -1 to 1 each way: turns the view a little. It
  /// does not keep it from coming to rest. Listened to only while the scene
  /// moves, so whoever reads the sensor can stop it for the rest of the time.
  final ValueListenable<Offset>? tilt;

  final ValueChanged<String?>? onCloseUp;
  final ValueChanged<String>? onTapCategory;
  final void Function(String categoryId, String paymentId)? onTapPayment;
  final ValueChanged<String>? onTapBill;
  final VoidCallback? onTapBalance;
  final VoidCallback? onBurst;

  /// After a burst: every planet is back in its orbit.
  final VoidCallback? onGathered;
  final ValueChanged<PlanetsQuality>? onQuality;

  /// The shaders could not be loaded. Show the month another way.
  final ValueChanged<Object>? onFailed;

  @override
  State<PlanetsView> createState() => _PlanetsViewState();
}

class _PlanetsViewState extends State<PlanetsView>
    with TickerProviderStateMixin {
  PlanetArt? _art;
  PlanetsScene? _scene;
  ScenePainter? _painter;
  final _board = NameBoard(), _pace = FramePace(), _flow = GlobalKey();
  late final Ticker _ticker = createTicker(_tick);
  late final _fade = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 350),
    value: 1,
  );
  late final AppLifecycleListener _lifecycle;
  final _lighting = ValueNotifier(0.0);
  Duration? _last;
  late PlanetsQuality _quality = widget.quality;
  bool _reduce = false,
      _failed = false,
      _taking = false,
      _lit = false,
      _healing = false,
      _checking = false;
  PlanetArt? _shaders;
  int _warmed = 0;
  String? _told;
  double _heard = 0;

  /// Whether the pictures are this view's own to let go of.
  bool _mine = false;

  /// Seconds since something last happened, and whether it has come to rest.
  double _calm = 0, _waited = 0;
  bool _resting = false, _shown = true;

  // a still picture and the one before it
  ui.Image? _now, _before;
  bool _stale = true;

  bool get _still => _reduce || _quality == PlanetsQuality.still;

  @override
  void initState() {
    super.initState();
    widget.controller?._view = this;
    _lifecycle = AppLifecycleListener(
      onHide: () {
        _ticker.muted = true;
        _feel(null);
      },
      onShow: () {
        // a page or a lock over it may still cover it
        _ticker.muted = !TickerMode.getValuesNotifier(context).value.enabled;
        _last = null;
        _wake();
        _pace.rest();
        // once something is drawn on the screen again
        SchedulerBinding.instance.addPostFrameCallback((_) => _heal());
        SchedulerBinding.instance.scheduleFrame();
      },
    );
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final shown = TickerMode.valuesOf(context).enabled;
    if (shown && !_shown) _wake();
    _shown = shown;
    if (!shown) _feel(null);
    _setReduce();
    _pace.rest();
  }

  void _setReduce() {
    final reduce =
        widget.reduceMotion ??
        MediaQuery.maybeDisableAnimationsOf(context) ??
        false;
    if (reduce == _reduce) return _run();
    _reduce = reduce;
    _setStill();
  }

  @override
  void didUpdateWidget(PlanetsView old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      if (old.controller?._view == this) old.controller?._view = null;
      widget.controller?._view = this;
    }
    if (widget.quality != old.quality && widget.quality != _quality) {
      _quality = widget.quality;
      _painter?.quality = _quality;
      _pace.rest();
      _setStill();
    }
    if (widget.restAfter != old.restAfter) _wake();
    _setReduce();
    final s = _scene;
    if (s == null) return;
    if (old.top != widget.top || old.bottom != widget.bottom) {
      s.room(widget.top, widget.bottom);
      _wake();
      if (_still) _redraw(fade: false);
    }
    if (widget.month == old.month) return;
    _wake();
    _taking = true;
    s.show(widget.month, burst: widget.playBurst);
    _taking = false;
  }

  Future<void> _load() async {
    final had = widget.art,
        load = widget.load,
        mine = had == null && load == null;
    void shaders(PlanetArt a) => _shaders = a;
    try {
      final looks = PlanetsScene.looksFor(widget.month);
      final art =
          had ??
          await (load == null
              ? PlanetArt.load(looks, onShaders: shaders)
              : load(looks, shaders));
      _shaders = null;
      final ready = art.has(looks);
      // it may have been asked for with another month
      if (!ready) await art.want(looks);
      if (!mounted) {
        if (mine) art.dispose();
        return;
      }
      _art = art;
      // nothing was waited for, so there is no "Lighting the star" to fade out
      _lit = had != null && ready;
      _mine = mine;
      final s = _scene =
          PlanetsScene(widget.month, burst: widget.playBurst, still: _still)
            ..top = widget.top
            ..bottom = widget.bottom
            ..artReady = art.has
            ..onLooks = _want
            ..onBurst = (() => _later(() => widget.onBurst?.call()))
            ..onGathered = () => _later(() => widget.onGathered?.call());
      _painter = ScenePainter(s, art)
        ..quality = _quality
        ..warmed = _warmed;
      s.names.addListener(_changed);
      _last = null;
      _pace.rest();
      setState(() {});
      _run();
      _remember();
      // it may show another month by now than the one it was painted for
      _want(PlanetsScene.looksFor(widget.month));
    } catch (e) {
      _fail(e);
    }
  }

  void _fail(Object e) {
    if (!mounted || _failed) return;
    _ticker.stop();
    setState(() => _failed = true);
    widget.onFailed?.call(e);
  }

  /// Paints the worlds a new month or category needs.
  void _want(Set<WorldLook> looks) {
    final art = _art!;
    if (art.has(looks)) return;
    art.want(looks).then((_) {
      if (!mounted) return;
      if (_still) _redraw();
      _remember();
    }, onError: _fail);
  }

  /// Only a help for later: failing at it changes nothing now.
  void _remember() => _art!.remember().catchError((Object _) {});

  /// A phone short of memory may have thrown the painted pictures away while
  /// the app was in the background. They are painted again behind "Lighting
  /// the star".
  Future<void> _heal() async {
    final art = _art;
    if (art == null || _checking) return;
    _checking = true;
    try {
      final lost = await art.heal(
        onLost: () {
          if (!mounted) return;
          setState(() {
            _healing = true;
            _lit = false;
          });
        },
      );
      if (lost && mounted && _still) _redraw(fade: false);
    } catch (_) {
      // it could not be looked at: the pictures stay as they are
    } finally {
      _checking = false;
      if (mounted && _healing) setState(() => _healing = false);
      _last = null;
      _pace.rest();
    }
  }

  /// Something happened: it moves again, for [PlanetsView.restAfter] at least.
  void _wake() {
    _calm = _waited = 0;
    _board.hold = false;
    if (!_resting) return;
    _resting = false;
    _pace.rest();
    _run();
  }

  /// How long it takes to come to a stop.
  static const _slowing = 2.0;

  /// How fast time goes: 1, and less and less on the way to a rest.
  double _speed(double dt, PlanetsScene s) {
    final after = widget.restAfter;
    if (after == null || s.busy) {
      _calm = 0;
      return 1;
    }
    _calm += dt;
    final rest = after.inMicroseconds / 1e6;
    // it waits, though not for long, until every name has found its place
    if (_calm > rest && !_board.hold) {
      if (_board.settled || _waited > 6) {
        _board.hold = true;
      } else {
        _waited += dt;
        _calm = rest;
      }
    }
    final x = (_calm - rest) / _slowing;
    if (x >= 1) {
      _resting = true;
      _run();
    }
    return 1 - ease(x);
  }

  void _run() {
    final go = !_failed && !_resting && (_scene == null ? !_reduce : !_still);
    if (go && !_ticker.isActive) _ticker.start();
    if (!go && _ticker.isActive) _ticker.stop();
    if (!go) {
      _last = null;
      _feel(null);
    }
  }

  /// The [PlanetsView.tilt] that is listened to: read at each step, the
  /// listening itself only says that it is wanted.
  ValueListenable<Offset>? _felt;

  void _feel(ValueListenable<Offset>? tilt) {
    if (tilt == _felt) return;
    _felt?.removeListener(_onTilt);
    _felt = tilt?..addListener(_onTilt);
  }

  void _onTilt() {}

  void _setStill() {
    final s = _scene;
    if (s != null && s.still != _still) {
      s.still = _still;
      if (_still) {
        _taking = true;
        s.settle();
        _taking = false;
        _redraw();
      }
    }
    _run();
  }

  void _tick(Duration elapsed) {
    final last = _last,
        dt = last == null
            ? 0.0
            : math.min(.1, (elapsed - last).inMicroseconds / 1e6);
    _last = elapsed;
    final s = _scene;
    if (s == null || _healing) {
      _lighting.value = elapsed.inMicroseconds / 1e6;
      return;
    }
    _feel(widget.tilt);
    s.tilt = widget.tilt?.value ?? Offset.zero;
    s.step(dt * _speed(dt, s));
    // a screen reader needs to know where names are, though not 60 times a second
    if (s.time - _heard > 1 && SemanticsBinding.instance.semanticsEnabled) {
      _heard = s.time;
      _flow.currentContext?.findRenderObject()?.markNeedsSemanticsUpdate();
    }
  }

  void _onTimings(List<FrameTiming> frames) {
    if (!mounted ||
        !widget.stepsDown ||
        _still ||
        _scene == null ||
        _healing ||
        !_ticker.isTicking) {
      return _pace.rest();
    }
    if (!_pace.report(frames)) return;
    setState(() {
      _quality = _quality.next;
      _painter!.quality = _quality;
    });
    _setStill();
    widget.onQuality?.call(_quality);
  }

  /// The scene shows something else now, or its list of names is another.
  void _changed() {
    final s = _scene;
    if (!mounted || s == null) return;
    if (!s.leaping) _art!.keepOnly({for (final p in s.planets) p.look});
    if (s.focus != _told) {
      _told = s.focus;
      final id = s.focus;
      _later(() => widget.onCloseUp?.call(id));
    }
    if (_still) _redraw();
    if (!_taking) setState(() {});
  }

  /// Tells the app something, but never in the middle of building.
  void _later(VoidCallback tell) {
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) tell();
      });
    } else {
      tell();
    }
  }

  void _redraw({bool fade = true}) {
    _stale = true;
    if (fade && _now != null) {
      _fade.forward(from: 0);
    } else {
      _fade.value = 1;
    }
    _scene?.touch();
  }

  void _visit(String? id) {
    _wake();
    _scene?.visit(id);
  }

  // ---- fingers ----

  final _fingers = <int, Offset>{};
  double _moved = 0;
  bool _pinched = false, _turning = false;
  Duration _movedAt = Duration.zero;

  void _down(PointerDownEvent e) {
    final s = _scene;
    if (s == null || _healing) return;
    _wake();
    _fingers[e.pointer] = e.localPosition;
    if (_fingers.length > 1) {
      _pinched = true;
    } else {
      _pinched = false;
      _moved = 0;
      s.spinX = s.spinY = 0;
    }
    s.held = true;
  }

  void _move(PointerMoveEvent e) {
    final s = _scene, from = _fingers[e.pointer], to = e.localPosition;
    if (s == null || from == null) return;
    _fingers[e.pointer] = to;
    if (_quality == PlanetsQuality.still) {
      _moved += (to - from).distance;
      return;
    }
    if (_fingers.length > 1) {
      final other = _fingers.entries
          .firstWhere((f) => f.key != e.pointer)
          .value;
      s.pinch(
        math.max((from - other).distance, 24) /
            math.max((to - other).distance, 24),
      );
    } else {
      final d = (to - from) * (.0095 / s.scale),
          dt = ((e.timeStamp - _movedAt).inMicroseconds / 1e6).clamp(.004, .05);
      _movedAt = e.timeStamp;
      _moved += (to - from).dx.abs() + (to - from).dy.abs();
      if (_moved <= 7) return;
      s.turn(d.dx, d.dy);
      s.spinX = mix(s.spinX, d.dx / dt, .4);
      s.spinY = mix(s.spinY, d.dy / dt, .4);
    }
    if (_reduce) {
      _turning = true;
      s.step(0);
    }
  }

  void _up(PointerEvent e) {
    final s = _scene, at = _fingers.remove(e.pointer);
    if (s == null || at == null || _fingers.isNotEmpty) return;
    s.held = false;
    if (_reduce ||
        _pinched ||
        e is PointerCancelEvent ||
        (e.timeStamp - _movedAt).inMilliseconds > 90) {
      s.spinX = s.spinY = 0;
    }
    s.spinX = s.spinX.clamp(-7, 7);
    s.spinY = s.spinY.clamp(-7, 7);
    if (_turning) {
      _turning = false;
      // back to the angle it is easy to read at, seen from this side
      s.settle();
      _redraw();
    }
    // two fingers on it at any time was a pinch, and lifting them is no tap
    if (_pinched || _moved > 7 || e is PointerCancelEvent || s.leaping) return;
    _tap(_board.hit(at) ?? s.hit(at.dx, at.dy));
  }

  void _tap(String? key) {
    final s = _scene;
    if (s == null || _healing) return;
    _wake();
    if (key == null) {
      if (s.focus != null) _visit(null);
    } else if (key == Tag.star) {
      widget.onTapBalance?.call();
    } else if (key == Tag.smaller) {
      _visit(Tag.smaller);
    } else {
      final id = key.substring(2);
      switch (key[0]) {
        case 'c' when s.focus == id:
          widget.onTapCategory?.call(id);
        case 'c':
          _visit(id);
        case 'b' when s.focus == PlanetsView.billKey(id):
          widget.onTapBill?.call(id);
        case 'b':
          _visit(PlanetsView.billKey(id));
        case 'p':
          final v = s.visited, n = int.parse(id);
          if (v != null && n < v.latest.length) {
            widget.onTapPayment?.call(v.id, v.latest[n].id);
          }
      }
    }
  }

  @override
  void dispose() {
    if (widget.controller?._view == this) widget.controller?._view = null;
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    _lifecycle.dispose();
    _feel(null);
    _ticker.dispose();
    _fade.dispose();
    _lighting.dispose();
    _scene?.dispose();
    _painter?.dispose();
    _now?.dispose();
    _before?.dispose();
    if (_mine) _art?.dispose();
    super.dispose();
  }

  // ---- what is on the screen ----

  void _paintStill(Canvas canvas, Size size, double dpr) {
    if (_turning) {
      _painter!.paint(canvas, size, dpr);
      return;
    }
    if (_stale ||
        _now == null ||
        _now!.width != (size.width * dpr).ceil() ||
        _now!.height != (size.height * dpr).ceil()) {
      _before?.dispose();
      _before = _now;
      _now = _painter!.picture(size, dpr);
      _stale = false;
    }
    void draw(ui.Image i, double a) => canvas.drawImageRect(
      i,
      Rect.fromLTWH(0, 0, i.width.toDouble(), i.height.toDouble()),
      Offset.zero & size,
      Paint()..color = Color.fromRGBO(0, 0, 0, a),
    );
    if (_fade.value < 1 && _before != null) draw(_before!, 1);
    draw(_now!, _before == null ? 1 : _fade.value);
  }

  List<(String, Widget)> _names(PlanetsScene s) {
    final m = s.month,
        money = widget.formatAmount,
        small = s.belt.fold(0.0, (a, b) => a + b.cat.at(m.day)),
        v = s.visited;
    var turn = 1.0;
    (String, Widget) name(
      String key,
      String title,
      String under,
      String spoken, {
      String? hint,
    }) => (
      key,
      Semantics(
        container: true,
        button: true,
        label: spoken,
        onTapHint: hint,
        sortKey: OrdinalSortKey(turn++),
        onTap: () => _tap(key),
        child: ExcludeSemantics(
          child: _Kept(
            words: (
              title,
              under,
              _art?.version,
              widget.textScaler,
              MediaQuery.maybeTextScalerOf(context),
              DefaultTextStyle.of(context).style,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    height: 1.15,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                Text(
                  under,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    height: 1.13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return [
      (
        Tag.star,
        Semantics(
          container: true,
          button: widget.onTapBalance != null,
          label:
              'Your balance, ${money(m.balance)}${s.below ? ', below zero' : ''}',
          sortKey: const OrdinalSortKey(0),
          onTap: widget.onTapBalance == null ? null : () => _tap(Tag.star),
          child: const SizedBox.square(dimension: 48),
        ),
      ),
      if (v != null)
        for (final (i, p) in v.latest.take(4).indexed)
          name(
            'p:$i',
            p.name,
            money(p.amount),
            '${p.name}, ${money(p.amount)}, payment in ${v.name}',
          ),
      for (final p in [
        ...s.planets,
      ]..sort((a, b) => b.cat.amount.compareTo(a.cat.amount)))
        name(
          'c:${p.cat.id}',
          p.cat.name,
          money(p.cat.at(m.day)),
          '${p.cat.name}, ${money(p.cat.at(m.day))} spent',
          hint: s.focus == p.cat.id ? 'see its payments' : 'fly there',
        ),
      if (s.belt.isNotEmpty)
        name(
          Tag.smaller,
          '${s.belt.length} smaller',
          money(small),
          '${s.belt.length} smaller ${s.belt.length == 1 ? 'category' : 'categories'}, ${money(small)} spent',
          hint: 'fly there',
        ),
      for (final b in s.belt)
        name(
          'c:${b.cat.id}',
          b.cat.name,
          money(b.cat.at(m.day)),
          '${b.cat.name}, ${money(b.cat.at(m.day))} spent',
          hint: s.focus == b.cat.id ? 'see its payments' : 'fly there',
        ),
      if (!s.below)
        for (final c in s.comets)
          name(
            'b:${c.bill.id}',
            c.bill.name,
            m.whenDue(c.bill),
            '${c.bill.name}, bill, ${m.whenDue(c.bill).toLowerCase()}',
            hint: s.focus == PlanetsView.billKey(c.bill.id)
                ? 'see the bill'
                : 'fly there',
          ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final s = _scene, dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1;
    if (_failed) {
      return const ColoredBox(
        color: Color(0xFF05060C),
        child: Center(
          child: Text(
            'The planets could not start',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 16, color: Color(0xFFFBFBFA)),
          ),
        ),
      );
    }
    final used = <String>{},
        names = [
          if (s != null)
            for (final n in _names(s))
              if (used.add(n.$1)) n,
        ];
    return ColoredBox(
      color: const Color(0xFF05060C),
      child: ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (s != null) ...[
              RepaintBoundary(
                child: CustomPaint(
                  willChange: !_still,
                  painter: _still
                      ? _Paint(
                          (c, z) => _paintStill(c, z, dpr),
                          Listenable.merge([s, _fade]),
                        )
                      : _Paint((c, z) => _painter!.paint(c, z, dpr), s),
                ),
              ),
              MediaQuery(
                data: (MediaQuery.maybeOf(context) ?? const MediaQueryData())
                    .copyWith(textScaler: widget.textScaler),
                child: DefaultTextStyle.merge(
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Color(0xFFFBFBFA),
                    decoration: TextDecoration.none,
                    fontFeatures: [FontFeature.tabularFigures()],
                    shadows: _dark,
                  ),
                  child: Flow(
                    key: _flow,
                    delegate: _NamesDelegate(
                      s,
                      _board,
                      [for (final n in names) n.$1],
                      _still,
                      _fade,
                      dpr,
                    ),
                    children: [
                      for (final n in names)
                        KeyedSubtree(key: ValueKey(n.$1), child: n.$2),
                    ],
                  ),
                ),
              ),
              // Every finger is this view's own: no page behind it scrolls
              // along, and a pinch is never mistaken for a tap.
              Listener(
                onPointerDown: _down,
                onPointerMove: _move,
                onPointerUp: _up,
                onPointerCancel: _up,
                child: RawGestureDetector(
                  behavior: HitTestBehavior.opaque,
                  excludeFromSemantics: true,
                  gestures: {
                    EagerGestureRecognizer:
                        GestureRecognizerFactoryWithHandlers<
                          EagerGestureRecognizer
                        >(EagerGestureRecognizer.new, (_) {}),
                  },
                ),
              ),
            ],
            if (!_lit)
              IgnorePointer(
                child: AnimatedOpacity(
                  opacity: s == null || _healing ? 1 : 0,
                  duration: Duration(milliseconds: _healing ? 0 : 400),
                  onEnd: () => _later(
                    () => setState(() => _lit = _scene != null && !_healing),
                  ),
                  child: Semantics(
                    liveRegion: true,
                    child: CustomPaint(
                      painter: _Paint(_paintLighting, _lighting),
                      child: Align(
                        alignment: const Alignment(0, .1),
                        child: Text(
                          'Lighting the star',
                          style: DefaultTextStyle.of(context).style.copyWith(
                            fontSize: 16,
                            color: const Color(0xFFC3C7DA),
                            decoration: TextDecoration.none,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  static const _dark = [
    Shadow(color: Color(0xFF05060C), blurRadius: 3),
    Shadow(color: Color(0xFF05060C), blurRadius: 5),
    Shadow(color: Color(0xFF05060C), blurRadius: 10),
  ];

  /// A small star that glows up and down while the pictures are painted.
  void _paintLighting(Canvas canvas, Size size) {
    if (_warmed < PlanetArt.drawing) _shaders?.warm(canvas, _warmed++);
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFF05060C),
    );
    final room = size.height - widget.top - widget.bottom,
        at = Offset(size.width / 2, widget.top + room * .4715),
        glow = .75 + .25 * math.sin(_lighting.value * 2.4);
    canvas.drawCircle(
      at,
      70,
      Paint()
        ..shader = ui.Gradient.radial(
          at,
          70,
          [
            Color.fromRGBO(233, 240, 255, glow),
            Color.fromRGBO(120, 150, 255, .55 * glow),
            const Color(0x00405CFF),
          ],
          const [0, .12, 1],
        ),
    );
  }
}

/// A name kept as a small picture. Its soft shadows are costly to draw, and it
/// moves on every frame but rarely says anything new.
class _Kept extends StatefulWidget {
  const _Kept({required this.words, required this.child});
  static const room = EdgeInsets.symmetric(horizontal: 14, vertical: 12);

  /// Everything its look depends on.
  final Object words;
  final Widget child;
  @override
  State<_Kept> createState() => _KeptState();
}

class _KeptState extends State<_Kept> {
  final _picture = SnapshotController(allowSnapshotting: true);

  @override
  void didUpdateWidget(_Kept old) {
    super.didUpdateWidget(old);
    if (old.words != widget.words) _picture.clear();
  }

  @override
  void dispose() {
    _picture.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SnapshotWidget(
    controller: _picture,
    mode: SnapshotMode.permissive,
    child: Padding(padding: _Kept.room, child: widget.child),
  );
}

class _Paint extends CustomPainter {
  _Paint(this.draw, Listenable repaint) : super(repaint: repaint);
  final void Function(Canvas canvas, Size size) draw;
  @override
  void paint(Canvas canvas, Size size) => draw(canvas, size);
  @override
  bool shouldRepaint(_Paint old) => true;
}

/// Puts each name where the board says, without laying anything out again.
class _NamesDelegate extends FlowDelegate {
  _NamesDelegate(
    this.scene,
    this.board,
    this.keys,
    this.still,
    this.fade,
    this.dpr,
  ) : super(repaint: Listenable.merge([scene, fade]));
  final PlanetsScene scene;
  final NameBoard board;
  final List<String> keys;
  final bool still;
  final Animation<double> fade;
  final double dpr;

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints c) =>
      BoxConstraints(maxWidth: math.max(100, c.maxWidth * .5 + 16));

  @override
  void paintChildren(FlowPaintingContext context) {
    scene.fit(context.size.width, context.size.height);
    final whole = [
      for (var i = 0; i < keys.length; i++) context.getChildSize(i)!,
    ];
    // what the letters fill, without the room kept for their shadow
    final sizes = {
      for (var i = 0; i < keys.length; i++)
        keys[i]: Size(
          whole[i].width - _Kept.room.horizontal + 12,
          whole[i].height - _Kept.room.vertical + 6,
        ),
    };
    board.keepUp(scene, sizes, still: still);
    for (var i = 0; i < keys.length; i++) {
      final n = board[keys[i]], size = whole[i];
      // A name without room still has a place, for a screen reader.
      final at = n == null || n.key == Tag.star
          ? (n?.at ?? Offset.zero)
          : Offset(
              n.at.dx,
              n.at.dy.clamp(
                scene.top + n.halfH,
                math.max(
                  scene.top + n.halfH,
                  scene.height - scene.bottom - n.halfH,
                ),
              ),
            );
      final o = (n?.opacity ?? 0) * (still ? fade.value : 1),
          x = n != null && n.showing ? n.at : at;
      context.paintChild(
        i,
        // whole screen pixels keep small letters from shivering
        transform: Matrix4.translationValues(
          ((x.dx - size.width / 2) * dpr).roundToDouble() / dpr,
          ((x.dy - size.height / 2) * dpr).roundToDouble() / dpr,
          0,
        ),
        opacity: o > .985 ? 1 : (o < .015 ? 0 : o),
      );
    }
  }

  @override
  bool shouldRepaint(_NamesDelegate old) => true;
  @override
  bool shouldRelayout(_NamesDelegate old) => !listEquals(old.keys, keys);
}
