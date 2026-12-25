import 'package:flutter/material.dart';

import '../look/look_colors.dart';
import '../utils/app_theme.dart';
import '../utils/haptics.dart';

/// Tones for [showAppToast]: each picks the icon's tint and a fallback icon.
/// Call sites pass the operation's own icon; the tone says what kind of
/// outcome it was: [change] edits (accent), [removal] deletes and discards
/// (the destructive rose), [success] confirmations and saves (green).
enum AppToastTone { success, change, removal, error, info }

/// The app's toast: a pill just above the nav bar (shape and colours come
/// from the theme's snackBarTheme) led by a tinted status icon, so the
/// outcome reads at a glance before the words do. The Add button moves up
/// while it shows.
///
/// A newer toast replaces the current one rather than stacking.
void showAppToast(
  BuildContext context,
  String message, {
  AppToastTone tone = AppToastTone.info,
  IconData? icon,
  String? actionLabel,
  VoidCallback? onAction,
  Duration duration = const Duration(seconds: 4),
}) => showAppToastOn(
  ScaffoldMessenger.of(context),
  message,
  tone: tone,
  icon: icon,
  actionLabel: actionLabel,
  onAction: onAction,
  duration: duration,
);

/// While true, toasts wait, and show in order once it turns false. The lock
/// gate holds them so that nothing (an auto-import count, say) appears over
/// the lock screen.
final ValueNotifier<bool> holdToasts = ValueNotifier<bool>(false);

/// How many held toasts survive a long lock; the oldest go first.
const int kMaxHeldToasts = 3;

/// Toasts asked for while [holdToasts] was set, oldest first. `queue` is
/// true for all but the first on release, so they follow one another
/// instead of each replacing the last.
final List<({String message, void Function(bool queue) show})> _heldToasts = [];

/// Forgets held toasts without showing them: the gate going away is not an
/// unlock, and its messenger may be tearing down with it.
void dropHeldToasts() {
  if (_heldToasts.isNotEmpty) holdToasts.removeListener(_releaseHeldToast);
  _heldToasts.clear();
}

void _releaseHeldToast() {
  if (holdToasts.value) return;
  holdToasts.removeListener(_releaseHeldToast);
  final toasts = [..._heldToasts];
  _heldToasts.clear();
  for (final (i, t) in toasts.indexed) {
    t.show(i > 0);
  }
}

/// [showAppToast] for call sites that captured the messenger before an
/// await, where the original context may be gone by the time the outcome is
/// known. Colours resolve inside the snackbar's own context, so no theme is
/// read through the stale one.
void showAppToastOn(
  ScaffoldMessengerState messenger,
  String message, {
  AppToastTone tone = AppToastTone.info,
  IconData? icon,
  String? actionLabel,
  VoidCallback? onAction,
  Duration duration = const Duration(seconds: 4),
}) {
  if (holdToasts.value) {
    if (_heldToasts.isEmpty) holdToasts.addListener(_releaseHeldToast);
    // The same message twice (two resumes while locked) shows once.
    _heldToasts.removeWhere((t) => t.message == message);
    _heldToasts.add((
      message: message,
      show: (queue) {
        if (!messenger.mounted) return;
        _showToast(
          messenger,
          message,
          tone: tone,
          icon: icon,
          actionLabel: actionLabel,
          onAction: onAction,
          duration: duration,
          queue: queue,
        );
      },
    ));
    while (_heldToasts.length > kMaxHeldToasts) {
      _heldToasts.removeAt(0);
    }
    return;
  }
  _showToast(
    messenger,
    message,
    tone: tone,
    icon: icon,
    actionLabel: actionLabel,
    onAction: onAction,
    duration: duration,
  );
}

/// [queue] lines the toast up behind the current one instead of replacing
/// it; only held toasts replayed after an unlock use it.
void _showToast(
  ScaffoldMessengerState messenger,
  String message, {
  required AppToastTone tone,
  required IconData? icon,
  required String? actionLabel,
  required VoidCallback? onAction,
  required Duration duration,
  bool queue = false,
}) {
  // clearSnackBars, not hideCurrentSnackBar: held toasts replayed after an
  // unlock may still be queued, and a newer toast must not wait behind them.
  if (!queue) messenger.clearSnackBars();
  final hasAction = actionLabel != null && onAction != null;
  // The action can be tapped again during the exit animation.
  var fired = false;
  final controller = messenger.showSnackBar(
    SnackBar(
      duration: duration,
      // With no SnackBarAction, Flutter no longer keeps an actionable toast
      // up for screen-reader users; they need the time to reach Undo.
      persist:
          hasAction &&
          MediaQuery.maybeAccessibleNavigationOf(messenger.context) == true,
      // The pill's shadow spills past the bar.
      clipBehavior: Clip.none,
      // A fixed bar makes the Scaffold lift the Add button above the toast
      // while it shows. The bar itself is invisible; the pill inside is the
      // toast, drawn from the theme's snackBarTheme colours and shape.
      behavior: SnackBarBehavior.fixed,
      backgroundColor: Colors.transparent,
      elevation: 0,
      padding: EdgeInsets.zero,
      shape: const RoundedRectangleBorder(),
      content: Builder(
        builder: (context) {
          final theme = Theme.of(context);
          final scheme = theme.colorScheme;
          final bar = theme.snackBarTheme;
          final (fallback, tint) = switch (tone) {
            AppToastTone.success => (Icons.check, AppColors.of(context).green),
            AppToastTone.change => (Icons.edit_outlined, scheme.primary),
            AppToastTone.removal => (Icons.delete_outline, scheme.error),
            AppToastTone.error => (Icons.error_outline, scheme.error),
            AppToastTone.info => (Icons.info_outline, scheme.onSurfaceVariant),
          };
          // The new look's pill is ink, so its icon and words take the
          // page's colour.
          final onInk = theme.extension<LookColors>()?.bg;
          final color = onInk ?? tint;
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Material(
              color: bar.backgroundColor ?? scheme.surfaceContainerHigh,
              shape:
                  bar.shape ??
                  RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.button),
                  ),
              elevation: bar.elevation ?? 6,
              clipBehavior: Clip.antiAlias,
              child: Padding(
                padding: EdgeInsetsDirectional.fromSTEB(
                  16,
                  hasAction ? 4 : 12,
                  hasAction ? 4 : 16,
                  hasAction ? 4 : 12,
                ),
                child: Row(
                  children: [
                    Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.15),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(icon ?? fallback, size: 16, color: color),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        message,
                        style: onInk == null ? null : bar.contentTextStyle,
                      ),
                    ),
                    if (actionLabel != null && onAction != null)
                      TextButton(
                        style: TextButton.styleFrom(
                          foregroundColor:
                              bar.actionTextColor ?? scheme.primary,
                        ),
                        onPressed: () {
                          if (fired) return;
                          fired = true;
                          messenger.hideCurrentSnackBar(
                            reason: SnackBarClosedReason.action,
                          );
                          onAction();
                        },
                        child: Text(actionLabel),
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    ),
  );
  // A ToastHost lets its strip take taps while this pill shows. State.context
  // throws once the messenger is unmounted.
  if (messenger.mounted) {
    messenger.context.findAncestorStateOfType<_ToastHostState>()?._shown(
      controller,
    );
  }
}

/// Gives a sheet or dialog its own toast: the app's pill drawn on top of
/// it, in a strip at its bottom that takes taps only while a pill shows.
///
/// Use it on a sheet or dialog that shows a toast while it stays open. Never
/// use it on one that toasts after closing: the host's messenger goes with
/// it, and the toast with them; that toast belongs on the page's messenger.
class ToastHost extends StatefulWidget {
  const ToastHost({super.key, required this.child});

  final Widget child;

  @override
  State<ToastHost> createState() => _ToastHostState();
}

class _ToastHostState extends State<ToastHost> {
  /// The newest pill shown on this host's messenger, until it closes; the
  /// strip ignores taps while there is none. Only the newest counts:
  /// clearSnackBars drops older queued pills without completing their
  /// `closed` futures, so a count of open pills could stick above zero
  /// and leave the strip blocking taps.
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _latest;

  void _shown(ScaffoldFeatureController<SnackBar, SnackBarClosedReason> c) {
    setState(() => _latest = c);
    c.closed.whenComplete(() {
      if (mounted && identical(_latest, c)) setState(() => _latest = null);
    });
  }

  @override
  Widget build(BuildContext context) {
    // A strip, not a Scaffold filling the host: a full Scaffold would stretch
    // a short sheet to full height and its Material would swallow every tap.
    return ScaffoldMessenger(
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          widget.child,
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height:
                MediaQuery.textScalerOf(context).scale(96) +
                MediaQuery.viewPaddingOf(context).bottom,
            child: IgnorePointer(
              ignoring: _latest == null,
              child: const Scaffold(
                backgroundColor: Colors.transparent,
                resizeToAvoidBottomInset: false,
                body: SizedBox.shrink(),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The app's delete model: destructive taps act immediately and offer a
/// short Undo window here, instead of interrupting with a confirmation
/// dialog. Confirmation dialogs are reserved for bulk or truly
/// unrecoverable actions (confirm-all, delete-all, merge).
///
/// A newer snackbar replaces the current one, which simply forfeits that
/// undo window — acceptable, and far less intrusive than stacking them.
///
/// [icon] is required: it names the operation being undone (a bin for a
/// delete, a link for a pairing), so no two operations share a generic icon.
void showUndoSnackBar(
  BuildContext context,
  String message,
  VoidCallback onUndo, {
  required IconData icon,
  AppToastTone tone = AppToastTone.change,
}) => showUndoSnackBarOn(
  ScaffoldMessenger.of(context),
  message,
  onUndo,
  icon: icon,
  tone: tone,
);

/// [showUndoSnackBar] on a given messenger: a sheet that closes as it
/// offers Undo sends the toast to the page it was opened from.
void showUndoSnackBarOn(
  ScaffoldMessengerState messenger,
  String message,
  VoidCallback onUndo, {
  required IconData icon,
  AppToastTone tone = AppToastTone.change,
}) {
  // Every delete comes through here, so this is the one place it is felt.
  if (tone == AppToastTone.removal) Haptics.thud();
  showAppToastOn(
    messenger,
    message,
    tone: tone,
    icon: icon,
    actionLabel: 'Undo',
    onAction: onUndo,
    duration: const Duration(seconds: 5),
  );
}
