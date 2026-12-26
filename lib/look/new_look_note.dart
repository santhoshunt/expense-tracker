import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/settings_provider.dart';
import '../widgets/undo_snackbar.dart';
import 'look_colors.dart';
import 'look_parts.dart';
import 'look_theme.dart';

/// Over the month map, once, for someone who updated into the new look
/// ([SettingsProvider.lookNote]): what changed, and the way back.
class NewLookNote extends StatelessWidget {
  const NewLookNote({super.key});

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final settings = context.read<SettingsProvider>();
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(kLookRadius),
        border: Border.all(color: look.line, width: 1.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              'The app has a new look',
              style: TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w600,
                color: look.ink,
              ),
            ),
          ),
          const LookNote(
            'This month opens as a map: each block is a category, sized by '
            'what it cost. Your payments, budgets and settings are as they '
            'were. You can change it any time in Settings, Appearance, Look.',
          ),
          LookChoices([
            LookChip(
              'Keep it',
              on: true,
              onTap: () {
                // The map moves up under the finger.
                holdTaps(Navigator.of(context));
                settings.setLook(AppLook.map);
              },
            ),
            LookChip(
              'Back to Classic',
              onTap: () {
                holdTaps(Navigator.of(context));
                showAppToast(
                  context,
                  'Classic is back. Map is in Settings, Appearance, Look.',
                );
                settings.setLook(AppLook.classic);
              },
            ),
          ]),
        ],
      ),
    );
  }
}
