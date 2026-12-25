import 'package:flutter/material.dart';

import '../services/update_service.dart' show availableUpdate;
import '../widgets/balance_gap_card.dart';
import '../widgets/card_limit_card.dart';
import '../widgets/import_health_banner.dart';
import '../widgets/update_banner.dart';
import 'look_parts.dart';

/// Opens what the app has to say.
void openLookNotices(BuildContext context) =>
    openLookPage(context, 'notices', (_) => const LookNoticesPage());

/// Bank alerts that stopped or could not be read, a card limit that looks too
/// low, payments the balances say are missing, and an app update, one under the other. The cards answer for
/// themselves and go as they are answered.
class LookNoticesPage extends StatefulWidget {
  const LookNoticesPage({super.key});

  @override
  State<LookNoticesPage> createState() => _LookNoticesPageState();
}

class _LookNoticesPageState extends State<LookNoticesPage> {
  /// The bank alerts' card has had the time to say whether it shows.
  bool _read = false;

  @override
  void initState() {
    super.initState();
    loadImportHealth(fromStorage: true).then((_) async {
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) setState(() => _read = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final gaps = watchBalanceGaps(context);
    final limits = watchLowLimits(context);
    return LookPage(
      title: 'Notices',
      body: ListenableBuilder(
        listenable: Listenable.merge([
          ImportHealthBanner.showing,
          availableUpdate,
        ]),
        builder: (context, _) {
          // Every notice there is, the most pressing first, and whether it
          // has something to say: a new one is one more line here, and one
          // more in the map's own order (_MapMonthState._more).
          final cards = <(bool, Widget)>[
            (ImportHealthBanner.showing.value, const ImportHealthBanner()),
            (
              limits.isNotEmpty,
              Padding(
                padding: EdgeInsets.only(bottom: limits.isEmpty ? 0 : 16),
                child: CardLimitNotice(limits),
              ),
            ),
            (
              gaps.isNotEmpty,
              Padding(
                padding: EdgeInsets.only(bottom: gaps.isEmpty ? 0 : 16),
                child: BalanceGapNotice(gaps),
              ),
            ),
            (
              UpdateBanner.showing(context, availableUpdate.value),
              const UpdateBanner(),
            ),
          ];
          return ListView(
            padding: const EdgeInsets.fromLTRB(kLookSide, 8, kLookSide, 24),
            children: [
              // All of them stay: the bank alerts' card has to be there to
              // say whether it shows.
              for (final (_, card) in cards) card,
              if (_read && !cards.any((c) => c.$1))
                const LookNote('Nothing to answer'),
            ],
          );
        },
      ),
    );
  }
}
