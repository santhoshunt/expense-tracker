import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:expense_tracker/planets/planets_art.dart';
import 'package:flutter/services.dart';

/// Where painted worlds are kept between runs; empty, small flat pictures
/// stand in for them. Painting in software takes minutes, so nothing that
/// runs on its own asks for it: `--dart-define=planets_pictures=<folder>`.
const kPlanetPictures = String.fromEnvironment('planets_pictures');

/// Call before any [PlanetArt.load].
void keepPictures() => PlanetArt.debugKeep = kPlanetPictures.isEmpty
    ? (name, paint) => _flat(name)
    : (name, paint) => _kept('$kPlanetPictures/$name.raw', paint);

/// One colour over one shape, both level: enough for every place, size, name
/// and tap.
Future<ui.Image> _flat(String name) {
  final (top, low) = name == 'sky'
      ? (0xFF1C2240, 0xFF1C2240)
      : name == 'clouds'
      ? (0xFF303030, 0xFF303030)
      : (0xFF9098B8, 0xFF808080);
  final r = ui.PictureRecorder();
  ui.Canvas(r)
    ..drawRect(
      const ui.Rect.fromLTWH(0, 0, 32, 16),
      ui.Paint()..color = ui.Color(top),
    )
    ..drawRect(
      const ui.Rect.fromLTWH(0, 16, 32, 16),
      ui.Paint()..color = ui.Color(low),
    );
  return r.endRecording().toImage(32, 32);
}

Future<ui.Image> _kept(String path, Future<ui.Image> Function() paint) async {
  final f = File(path);
  if (f.existsSync()) {
    final b = f.readAsBytesSync();
    final size = ByteData.sublistView(b, 0, 8);
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      Uint8List.sublistView(b, 8),
      size.getInt32(0),
      size.getInt32(4),
      ui.PixelFormat.rgba8888,
      done.complete,
    );
    return done.future;
  }
  final img = await paint();
  final px = (await img.toByteData())!.buffer.asUint8List();
  final size = ByteData(8)
    ..setInt32(0, img.width)
    ..setInt32(4, img.height);
  f
    ..createSync(recursive: true)
    ..writeAsBytesSync([...size.buffer.asUint8List(), ...px]);
  return img;
}

/// The app's own font file, which has the rupee sign, under the name Flutter
/// draws with in tests.
Future<void> loadFont() async {
  final font = FontLoader('Roboto');
  for (final f in ['Regular', 'Bold']) {
    font.addFont(
      File(
        'assets/fonts/NotoSans-$f.ttf',
      ).readAsBytes().then((b) => b.buffer.asByteData()),
    );
  }
  await font.load();
  // In every Flutter app's bundle, the tests' too.
  final icons = FontLoader('MaterialIcons')
    ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
  await icons.load();
}
