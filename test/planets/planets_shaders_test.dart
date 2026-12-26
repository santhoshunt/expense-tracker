import 'dart:io';
import 'dart:ui' as ui;

import 'package:expense_tracker/planets/planets_art.dart';
import 'package:flutter_test/flutter_test.dart';

/// A shader that is not listed in pubspec.yaml is not in the app, and nothing
/// says so until somebody opens the planets.
void main() {
  test('every shader file is listed and loads', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final files = [
      for (final f in Directory(PlanetArt.folder).listSync())
        if (f.path.endsWith('.frag')) f.uri.pathSegments.last,
    ]..sort();
    expect(files, hasLength(17));
    final spec = File('pubspec.yaml').readAsStringSync();
    for (final f in files) {
      expect(spec, contains('- ${PlanetArt.folder}/$f'));
      await ui.FragmentProgram.fromAsset('${PlanetArt.folder}/$f');
    }
  });

  test('the planets depend on nothing of the app', () {
    for (final f in Directory('lib/planets').listSync().whereType<File>()) {
      for (final line in f.readAsLinesSync()) {
        if (!line.startsWith('import ')) continue;
        expect(
          line,
          matches(RegExp("^import '(dart:|package:flutter/|planets_)")),
          reason: f.path,
        );
      }
    }
  });
}
