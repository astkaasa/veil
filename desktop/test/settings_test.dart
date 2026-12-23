import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:veil_desktop/desktop.dart';
import 'package:veil_desktop/web_session.dart';

void main() {
  late Directory dir;
  late File settings;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('veil-test-');
    settings = File('${dir.path}/settings.json');
  });
  tearDown(() => dir.delete(recursive: true));

  test('latest writes are atomic and survive reopening', () async {
    final store = SettingsStore(settings);
    await store.read();
    await Future.wait([
      store.set('site', 0),
      store.set('site', 1),
      store.set('quality0', '720p'),
      store.set('quality1', '480p'),
      store.set('bounds', [15, 25, 960, 640]),
    ]);
    final reopened = SettingsStore(settings);
    await reopened.read();
    expect(reopened.values, {
      'site': 1,
      'quality0': '720p',
      'quality1': '480p',
      'bounds': [15, 25, 960, 640],
    });
    expect(dir.listSync().length, 1);
  });
  test('invalid settings are rejected before mapping', () async {
    await settings.writeAsString('[]');
    await expectLater(SettingsStore(settings).read(), throwsFormatException);
  });
  test('unknown sites and fresh sessions cannot request cookies', () async {
    final web = WebSession(dir);
    expect(await web.open('https://other.invalid/', player: false), isFalse);
    expect(await web.cookies('https://www.pornhub.com/'), isNull);
    expect(await web.cookies('https://missav.ws.other.invalid/'), isNull);
    expect(web.media, isNull);
  });
}
