import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:provider/provider.dart';

import '../providers/finance_provider.dart';
import '../utils/dates.dart';
import '../utils/format.dart';
import '../utils/haptics.dart';
import 'look_colors.dart';

/// How long each day of the month shows while it plays.
const Duration kMapDay = Duration(milliseconds: 170);

/// The day the map stands at, and whether the days are running. Home owns
/// it: its top bar holds the controls and the map draws the day.
class MonthPlayer extends ChangeNotifier {
  /// The controls stand in the top bar.
  bool get isOpen => _open;
  bool _open = false;

  DateTime? _month;
  int? _day;
  Timer? _timer;

  /// The day [month] shows, null for all of it, so rows dated ahead of
  /// today count as they do on Breakdown.
  int? dayIn(DateTime month) => month == _month ? _day : null;
  bool playsIn(DateTime month) => month == _month && _timer != null;

  /// The last day of [month] there is to show: today, or a past month's
  /// last.
  static int lastDay(DateTime month, DateTime now) =>
      month.year == now.year && month.month == now.month
      ? now.day
      : daysInMonth(month.year, month.month);

  /// Whether [month] has days with something in them to run through.
  static bool canPlay(FinanceProvider finance, DateTime month) =>
      lastDay(month, finance.figuresNow) > 1 &&
      finance.expenseByCategory(month).any((e) => e.value > 0);

  /// Shows the controls and runs [month]'s days up to [last]. With [still]
  /// (Remove animations) they stand on the last day, for the slider.
  void open(DateTime month, int last, {required bool still}) {
    _open = true;
    _month = month;
    still ? _rest() : _run(last);
    _tell();
  }

  /// The play button: runs the days, or stops them where they are. With
  /// [still] it goes between the first day and the last, with no run of
  /// changes between them; the slider has the days.
  void toggle(DateTime month, int last, {required bool still}) {
    final day = dayIn(month);
    _month = month;
    if (_timer != null) {
      _stop();
    } else if (still) {
      _day = day == null ? 1 : null;
    } else {
      _run(last);
    }
    _tell();
  }

  /// A day picked on the slider; [last] is the whole month.
  void pick(DateTime month, int day, int last) {
    _stop();
    _month = month;
    _day = day >= last ? null : day;
    _tell();
  }

  /// Out of sight, a play ends on the whole month; with [picked], a day
  /// picked by hand goes too.
  void settle({bool picked = false}) {
    if (_timer == null && (!picked || _day == null)) return;
    _rest();
    _tell();
  }

  /// Takes the controls away; the map is back on the whole month.
  void close() {
    if (!_open && _day == null && _timer == null) return;
    _open = false;
    _rest();
    _tell();
  }

  void _run(int last) {
    _stop();
    _day = 1;
    _timer = Timer.periodic(kMapDay, (_) {
      final next = (_day ?? last) + 1;
      _day = next >= last ? null : next;
      if (_day == null) _stop();
      _tell();
    });
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  void _rest() {
    _stop();
    _day = null;
  }

  bool _gone = false;

  /// While widgets build (a sheet just covered the map), those listening
  /// hear of it after the frame.
  void _tell() {
    if (SchedulerBinding.instance.schedulerPhase !=
        SchedulerPhase.persistentCallbacks) {
      return notifyListeners();
    }
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!_gone) notifyListeners();
    });
  }

  @override
  void dispose() {
    _gone = true;
    _stop();
    super.dispose();
  }
}

/// The player's controls, in the top bar's place while it is open: play or
/// pause, the days, the date shown, and close.
class MonthPlayerBar extends StatefulWidget {
  final MonthPlayer player;
  final DateTime month;

  /// The close button, and whatever comes in front of the bar.
  final VoidCallback onClose;

  const MonthPlayerBar({
    super.key,
    required this.player,
    required this.month,
    required this.onClose,
  });

  @override
  State<MonthPlayerBar> createState() => _MonthPlayerBarState();
}

class _MonthPlayerBarState extends State<MonthPlayerBar> {
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) == false ||
        !TickerMode.valuesOf(context).enabled) {
      widget.onClose();
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.player,
    builder: (context, _) {
      final look = LookColors.of(context);
      final month = widget.month;
      final player = widget.player;
      final now = context.select<FinanceProvider, DateTime>(
        (f) => f.figuresNow,
      );
      if (!context.select<FinanceProvider, bool>(
        (f) => MonthPlayer.canPlay(f, month),
      )) {
        return const SizedBox.shrink();
      }
      final last = MonthPlayer.lastDay(month, now);
      final day = player.dayIn(month);
      final shown = day ?? last;
      final playing = player.playsIn(month);
      final thisMonth = month.year == now.year && month.month == now.month;
      return Row(
        children: [
          Tooltip(
            message: playing ? 'Stop' : 'Play the month',
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () {
                  Haptics.tick();
                  player.toggle(
                    month,
                    last,
                    still: MediaQuery.disableAnimationsOf(context),
                  );
                },
                // Drawn 1dp inside its 48dp tap area.
                child: Padding(
                  padding: const EdgeInsets.all(1),
                  child: Ink(
                    width: 46,
                    height: 46,
                    decoration: BoxDecoration(
                      color: look.panel,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                      size: 26,
                      color: look.ink,
                    ),
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: SliderTheme(
              data: SliderThemeData(
                trackHeight: 4,
                activeTrackColor: look.ink,
                inactiveTrackColor: look.line,
                thumbColor: look.ink,
                overlayColor: look.ink.withValues(alpha: 0.12),
                tickMarkShape: SliderTickMarkShape.noTickMark,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 9),
                showValueIndicator: ShowValueIndicator.never,
              ),
              child: Slider(
                min: 1,
                max: last.toDouble(),
                divisions: last - 1,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                value: shown.clamp(1, last).toDouble(),
                semanticFormatterCallback: (v) =>
                    '${v.round()} ${monthFormat.format(month)}',
                onChanged: (v) => player.pick(month, v.round(), last),
              ),
            ),
          ),
          ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: MediaQuery.textScalerOf(context).scale(48),
            ),
            child: Text(
              thisMonth && day == null
                  ? 'Today'
                  : dayMonthFormat.format(
                      DateTime(month.year, month.month, shown),
                    ),
              textAlign: TextAlign.end,
              maxLines: 1,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
                color: look.ink,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          IconButton(
            tooltip: 'Close the player',
            color: look.ink,
            icon: const Icon(Icons.close),
            onPressed: widget.onClose,
          ),
        ],
      );
    },
  );
}
