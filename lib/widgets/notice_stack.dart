import 'package:flutter/material.dart';

import '../services/update_service.dart';
import 'balance_gap_card.dart';
import 'card_limit_card.dart';
import 'import_health_banner.dart';
import 'update_banner.dart';

/// The Overview's notices (a newer release, bank alerts not importing, a
/// payment missing) in one slot: one at a time with "1 of 3" and arrows,
/// instead of a stack of cards pushing the balance down. Every card stays
/// mounted (the hidden ones offstage), so each keeps watching for its own
/// news.
class NoticeStack extends StatefulWidget {
  /// Starts on the import warning, for a visit opened to answer it.
  final bool importFirst;
  const NoticeStack({super.key, this.importFirst = false});

  @override
  State<NoticeStack> createState() => _NoticeStackState();
}

class _NoticeStackState extends State<NoticeStack> {
  /// The notice paged to: 0 the update, 1 the import warning, 2 a missing
  /// payment, 3 a card's limit. Its place in the pager moves as others come and go.
  late int _chosen = widget.importFirst ? 1 : 0;

  @override
  void didUpdateWidget(NoticeStack old) {
    super.didUpdateWidget(old);
    if (widget.importFirst != old.importFirst) {
      _chosen = widget.importFirst ? 1 : 0;
    }
  }

  /// A gap is asked about once its alert is 2 hours old, which nothing
  /// announces: coming back to the app looks again.
  late final AppLifecycleListener _lifecycle = AppLifecycleListener(
    onResume: () => setState(() {}),
  );

  @override
  void initState() {
    super.initState();
    _lifecycle;
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final gaps = watchBalanceGaps(context);
    final limits = watchLowLimits(context);
    return ValueListenableBuilder<UpdateList?>(
      valueListenable: availableUpdate,
      builder: (context, updates, _) => ValueListenableBuilder<bool>(
        valueListenable: ImportHealthBanner.showing,
        builder: (context, importShowing, _) {
          final up = [
            if (UpdateBanner.showing(context, updates)) 0,
            if (importShowing) 1,
            if (limits.isNotEmpty) 3,
            if (gaps.isNotEmpty) 2,
          ];
          final at = up.contains(_chosen) ? up.indexOf(_chosen) : 0;
          final shown = up.isEmpty ? null : up[at];
          final scheme = Theme.of(context).colorScheme;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Offstage(offstage: shown != 0, child: const UpdateBanner()),
              Offstage(offstage: shown != 1, child: const ImportHealthBanner()),
              Offstage(offstage: shown != 2, child: BalanceGapNotice(gaps)),
              Offstage(offstage: shown != 3, child: CardLimitNotice(limits)),
              if (up.length > 1)
                // Pulls up into the shown card's bottom gap.
                Transform.translate(
                  offset: const Offset(0, -12),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Text(
                        '${at + 1} of ${up.length}',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      IconButton(
                        tooltip: 'Previous notice',
                        onPressed: at == 0
                            ? null
                            : () => setState(() => _chosen = up[at - 1]),
                        icon: const Icon(Icons.chevron_left),
                      ),
                      IconButton(
                        tooltip: 'Next notice',
                        onPressed: at == up.length - 1
                            ? null
                            : () => setState(() => _chosen = up[at + 1]),
                        icon: const Icon(Icons.chevron_right),
                      ),
                    ],
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
