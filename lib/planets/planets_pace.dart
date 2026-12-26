import 'dart:ui' show FramePhase, FrameTiming;

/// How the scene is drawn, from the best looking to a picture that does not
/// move. A tap works on every level.
enum PlanetsQuality {
  full(scale: 1, stride: 1, holeSteps: 64, starLayers: 3),

  /// Three quarters of the screen's sharpness, half the dots.
  softer(scale: .75, stride: 2, holeSteps: 48, starLayers: 3),

  /// Just over half the sharpness, a third of the dots.
  light(scale: .55, stride: 3, holeSteps: 34, starLayers: 2),

  /// One picture, faded into the next when something changes.
  still(scale: 1, stride: 1, holeSteps: 64, starLayers: 3);

  const PlanetsQuality({
    required this.scale,
    required this.stride,
    required this.holeSteps,
    required this.starLayers,
  });

  /// Share of the screen's own resolution.
  final double scale;

  /// Every how manieth dot is drawn.
  final int stride;
  final int holeSteps, starLayers;

  PlanetsQuality get next =>
      values[index < values.length - 1 ? index + 1 : index];
}

/// Decides when a phone cannot keep up: the middle one of 50 frames takes
/// longer than 24 ms, twice in a row. The opening five seconds do not count,
/// nor does a single long wait.
class FramePace {
  FramePace({this.patience = 5000, this.window = 50, this.limit = 24});

  /// Milliseconds before it starts to look, and again after [rest].
  final double patience;
  final int window;
  final double limit;
  final _gaps = <double>[];
  double _seen = 0;
  int _bad = 0;
  int? _last;

  /// Starts over: after a change of quality, or when the scene comes back
  /// into view.
  void rest() {
    _gaps.clear();
    _seen = 0;
    _bad = 0;
    _last = null;
  }

  /// Takes what Flutter reports about finished frames. The time between two
  /// frames reaching the screen also shows a graphics chip that is behind,
  /// which the app's own time alone can miss.
  bool report(List<FrameTiming> frames) {
    var slow = false;
    for (final f in frames) {
      final at = f.timestampInMicroseconds(FramePhase.rasterFinish),
          last = _last;
      _last = at;
      if (last != null) slow = add((at - last) / 1000) || slow;
    }
    return slow;
  }

  /// Adds one gap between frames, in milliseconds. True when it is time to
  /// step down.
  bool add(double gap) {
    if (gap <= 0) return false;
    if (gap > 300) {
      _gaps.clear();
      return false;
    }
    _seen += gap;
    if (_seen < patience) return false;
    _gaps.add(gap);
    if (_gaps.length < window) return false;
    final middle = ([..._gaps]..sort())[window ~/ 2];
    _gaps.clear();
    _bad = middle > limit ? _bad + 1 : 0;
    if (_bad < 2) return false;
    rest();
    return true;
  }
}
