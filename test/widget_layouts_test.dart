import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// What a home screen widget may be made of. A view or a call outside these
/// lists builds, passes every other test, and shows "Problem loading widget"
/// on the phone.
void main() {
  const res = 'android/app/src/main/res';
  const kotlin = 'android/app/src/main/kotlin/com/fabletest/expense_tracker';

  /// The classes marked @RemoteView from Android 7 to 16. Later additions
  /// (CheckBox, Switch, RadioButton, RadioGroup in Android 12) are left out.
  const allowedViews = {
    'FrameLayout', 'LinearLayout', 'RelativeLayout', 'GridLayout', //
    'TextView', 'ImageView', 'Button', 'ImageButton', 'ProgressBar',
    'Chronometer', 'AnalogClock', 'ListView', 'GridView', 'StackView',
    'AdapterViewFlipper', 'ViewFlipper', 'ViewStub',
  };

  final manifest = File(
    'android/app/src/main/AndroidManifest.xml',
  ).readAsStringSync();
  final infos = {
    for (final m in RegExp(
      r'android\.appwidget\.provider"\s+android:resource="@xml/(\w+)"',
    ).allMatches(manifest))
      m[1]!: File('$res/xml/${m[1]}.xml').readAsStringSync(),
  };

  /// Every layout a widget or its picker preview uses.
  Iterable<File> layouts() => Directory('$res/layout')
      .listSync()
      .whereType<File>()
      .where((f) => f.path.endsWith('.xml'))
      .where((f) {
        final name = f.uri.pathSegments.last;
        return name.startsWith('look_') ||
            name.startsWith('home_widget_') ||
            name.startsWith('budget_widget');
      });

  test('widget layouts use only views a launcher accepts', () {
    var seen = 0;
    for (final f in layouts()) {
      final xml = f.readAsStringSync().replaceAll(
        RegExp('<!--.*?-->', dotAll: true),
        '',
      );
      for (final m in RegExp(r'<([A-Za-z][\w.]*)').allMatches(xml)) {
        expect(allowedViews, contains(m[1]), reason: f.path);
        seen++;
      }
    }
    expect(seen, greaterThan(500));
  });

  test('the New widgets call only what every Android from 7 accepts', () {
    // Each a method of RemoteViews since Android 7 or earlier.
    const calls = {
      'setImageViewResource', 'setViewVisibility', 'setTextViewText', //
      'setTextViewTextSize', 'setContentDescription', 'setViewPadding',
      'setOnClickPendingIntent', 'setOnClickFillInIntent', 'setInt',
    };
    // Each marked @RemotableViewMethod in Android 7's ImageView or TextView.
    const setters = {'setImageLevel', 'setColorFilter', 'setTextColor'};
    var seen = 0;
    for (final name in ['LookParts', 'LookWidgets', 'WidgetLook']) {
      final code = File('$kotlin/$name.kt').readAsStringSync();
      for (final m in RegExp(
        r'\b(?:v|it|views|this)\.(set[A-Z]\w*)\(',
      ).allMatches(code)) {
        if (m[1] == 'setColorInt') continue;
        expect(calls, contains(m[1]), reason: name);
        seen++;
      }
      for (final m in RegExp(r'"(set[A-Z]\w*)"').allMatches(code)) {
        expect(setters, contains(m[1]), reason: name);
      }
      // Pictures go to the launcher with the update; New sends none.
      expect(code, isNot(contains('setImageViewBitmap')));
      expect(code, isNot(contains('Bitmap.createBitmap')));
    }
    expect(seen, greaterThan(20));
    // The one newer call stands behind its version check.
    final look = File('$kotlin/WidgetLook.kt').readAsStringSync();
    expect('setColorInt('.allMatches(look), hasLength(1));
    expect(
      look,
      matches(
        RegExp(
          r'SDK_INT >= Build\.VERSION_CODES\.S\) \{\s+views\.setColorInt\(',
        ),
      ),
    );
  });

  test('a tinted outline says it has no fill, or Android fills it', () {
    for (final f in Directory('$res/drawable').listSync().whereType<File>()) {
      if (!f.uri.pathSegments.last.startsWith('look_')) continue;
      for (final m in RegExp(
        '<shape.*?</shape>',
        dotAll: true,
      ).allMatches(f.readAsStringSync())) {
        final shape = m[0]!;
        if (!shape.contains('<stroke')) continue;
        expect(
          shape.contains('<solid') || shape.contains('<gradient'),
          isTrue,
          reason: f.path,
        );
      }
    }
  });

  test('placed widgets keep their provider, layouts and picker entry', () {
    // A phone remembers a placed widget by its provider's class name: one
    // renamed or missing is a widget gone from the home screen.
    const providers = {
      'BudgetWidgetProvider': 'budget_widget',
      'BudgetWidgetDetailedProvider': 'budget_widget_detailed',
      'MonthPaceWidgetProvider': 'home_widget_pace',
      'UpcomingWidgetProvider': 'home_widget_upcoming',
      'TodayAddWidgetProvider': 'home_widget_today',
      'SpendingSplitWidgetProvider': 'home_widget_split',
      'BudgetsListWidgetProvider': 'home_widget_budgets',
      'RecentWidgetProvider': 'home_widget_recent',
      'QuickActionsWidgetProvider': 'home_widget_actions',
      'BigBillsWidgetProvider': 'home_widget_big_bills',
      'BigBillsCompactWidgetProvider': 'home_widget_big_bills_compact',
      'ThisWeekWidgetProvider': 'home_widget_week',
      'ThisWeekCompactWidgetProvider': 'home_widget_week_compact',
      'AccountsWidgetProvider': 'home_widget_accounts',
      'PaymentsToCheckWidgetProvider': 'home_widget_checks',
      'ExpectedBalanceWidgetProvider': 'home_widget_ahead',
      'ExpectedBalanceCompactWidgetProvider': 'home_widget_ahead_compact',
      'CardCycleWidgetProvider': 'home_widget_card',
      'SearchBarWidgetProvider': 'home_widget_search',
      'TripBudgetWidgetProvider': 'home_widget_trip',
      'CashInHandWidgetProvider': 'home_widget_cash',
      'SubscriptionsWidgetProvider': 'home_widget_subs',
      'WhoOwesYouWidgetProvider': 'home_widget_owed',
      'CashbacksWidgetProvider': 'home_widget_cashbacks',
      'HeatmapWidgetProvider': 'home_widget_heatmap',
    };
    expect(infos, hasLength(25));
    final code = Directory(
      kotlin,
    ).listSync().whereType<File>().map((f) => f.readAsStringSync()).join('\n');
    final look = File('$kotlin/LookWidgets.kt').readAsStringSync();
    for (final MapEntry(key: name, value: layout) in providers.entries) {
      expect(manifest, contains('android:name=".$name"'));
      expect(code, contains('class $name'));
      final info = infos['${layout}_info']!;
      expect(info, contains('initialLayout="@layout/$layout"'));
      expect(info, contains('previewLayout="@layout/${layout}_preview"'));
      expect(File('$res/layout/$layout.xml').existsSync(), isTrue);
      expect(File('$res/layout/${layout}_preview.xml').existsSync(), isTrue);
      // And each has a New drawing.
      expect(look, contains('$name::class.java.name ->'), reason: name);
    }
  });
}
