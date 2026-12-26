import 'dart:convert';
import 'dart:ui' show Brightness, Color;

import 'package:flutter/material.dart' show ThemeMode;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/transaction.dart';
import '../providers/finance_provider.dart';
import '../providers/settings_provider.dart';
import '../utils/format.dart';
import 'look_colors.dart';
import 'look_theme.dart' show lookColorsFor;
import 'map_layout.dart' show kMapBlocks;
import 'planets_month.dart' show worldOf;

/// How the home screen widgets draw. Kotlin knows these three words
/// (WidgetLook.kt) and nothing else of the look.
enum WidgetSkin { classic, map, space }

/// The one place that says how a look draws on the home screen. A new
/// [AppLook] does not compile until it is named here.
WidgetSkin widgetSkin(AppLook look, [WidgetChoice choice = WidgetChoice.app]) =>
    look == AppLook.classic
    ? WidgetSkin.classic
    : switch (choice) {
        WidgetChoice.map => WidgetSkin.map,
        WidgetChoice.space => WidgetSkin.space,
        WidgetChoice.app => switch (look) {
          AppLook.classic => WidgetSkin.classic,
          AppLook.map => WidgetSkin.map,
          AppLook.space => WidgetSkin.space,
        },
      };

/// [widgetSkin] of what is chosen in [settings]: the look that was picked,
/// not the one worn while the planets show over the map.
WidgetSkin widgetSkinOf(SettingsProvider settings) =>
    widgetSkin(settings.look, settings.widgetChoice);

/// The most rows a tall New Recent or Upcoming widget lists, the ones
/// Classic's have included.
const int kLookWidgetRows = 12;

/// Where Kotlin reads the skin and its colours (WidgetLook.kt).
const String kWidgetLookKey = 'widget_look_v1';

/// Bars and columns that stand for no category: lavender on the map, as the
/// app's budgets, and a star's blue in space.
const Color _mapBar = Color(0xFFA7A5FF);
const Color _spaceBar = Color(0xFF8FA8FF);

/// The skin and one set of colours for light and one for dark, so the launcher
/// can change them by itself when the theme follows the phone. Classic is its name alone. [as] stands in for
/// the skin [settings] ask for.
Map<String, dynamic> buildWidgetLook(
  FinanceProvider finance,
  SettingsProvider settings, {
  WidgetSkin? as,
}) {
  final skin = as ?? widgetSkinOf(settings);
  if (skin == WidgetSkin.classic) return {'skin': skin.name};
  Map<String, int> set(LookColors c) => {
    'bg': c.bg.toARGB32(),
    'panel': c.panel.toARGB32(),
    'ink': c.ink.toARGB32(),
    'mute': c.mute.toARGB32(),
    'line': c.line.toARGB32(),
    'out': c.out.toARGB32(),
    'income': c.income.toARGB32(),
    'main': c.main.toARGB32(),
    'onMain': c.onMain.toARGB32(),
    'bar': (skin == WidgetSkin.space ? _spaceBar : _mapBar).toARGB32(),
  };
  LookColors colors(Brightness b) => lookColorsFor(
    b,
    accent: settings.accent,
    palette: settings.palette,
    space: skin == WidgetSkin.space,
  );
  return {
    'skin': skin.name,
    'mode': switch (settings.mode) {
      ThemeMode.system => 'system',
      ThemeMode.light => 'light',
      ThemeMode.dark => 'dark',
    },
    'light': set(colors(Brightness.light)),
    'dark': set(colors(Brightness.dark)),
  };
}

/// Stores [look] for the widgets. Both services call it before they ask for
/// a redraw: whichever draws first has it.
Future<void> writeWidgetLook(SharedPreferences prefs, String look) =>
    prefs.setString(kWidgetLookKey, look);

/// [buildWidgetLook] as it is stored.
String widgetLookJson(FinanceProvider finance, SettingsProvider settings) =>
    jsonEncode(buildWidgetLook(finance, settings));

/// The balance at the top of the month map.
double widgetBalance(FinanceProvider finance) =>
    finance.hasNetAccounts ? finance.netWorth : finance.balance;

/// The figures the New widgets draw and Classic does not, as the snapshot's
/// `look` block: the month map's blocks and its striped block, last month's
/// running total, and every due day so "3 due" is counted on the day it is
/// drawn. [recent] and [upcoming] are the rows after those Classic's widgets
/// have, for a tall one.
Map<String, dynamic> buildLookBlock(
  FinanceProvider finance,
  SettingsProvider settings,
  DateTime month, {
  required List<int> dueDays,
  required int subscriptions,
  List<Map<String, dynamic>> recent = const [],
  List<Map<String, dynamic>> upcoming = const [],
}) {
  final spend = [
    for (final e in finance.expenseByCategory(month))
      if (e.value > 0) e,
  ];
  final rest = spend.skip(kMapBlocks);
  final more = rest.fold(0.0, (s, e) => s + e.value);
  // The map's own figure against the budget.
  final spent = finance.budgetSpentInMonth(month);
  final balance = widgetBalance(finance);
  final last = DateTime(month.year, month.month - 1);
  final byDay = finance.expenseByDayInMonth(last);
  var total = 0.0;
  final lastByDay = [for (var d = 1; d <= 31; d++) total += byDay[d] ?? 0];
  return {
    'blocks': [
      for (final e in spend.take(kMapBlocks))
        {
          'label': e.key.label,
          'amount': e.value,
          'amountLabel': fmtMoneyWhole(e.value),
          'fill': blockColor(e.key.color).toARGB32(),
          'planet': worldOf(e.key.id),
        },
    ],
    'moreCount': rest.length,
    'more': more,
    'spent': spent,
    'cap': settings.monthlyBudget,
    if (balance < 0) 'balance': balance,
    if (total > 0) ...{
      'lastLabel': monthFormat.format(last),
      'lastByDay': lastByDay,
    },
    'dueDays': dueDays,
    'subscriptions': subscriptions,
    'recent': recent,
    'upcoming': upcoming,
  };
}

/// What a row of the New widgets needs of its category: its block's colour,
/// its name and which of the nine worlds it is, as in the planets.
Map<String, dynamic> lookMark(TxCategory c) => {
  'fill': blockColor(c.color).toARGB32(),
  'cat': c.label,
  'planet': worldOf(c.id),
};
