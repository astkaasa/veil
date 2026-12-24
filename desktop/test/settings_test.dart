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
  test('unknown sites and fresh sessions do not use the browser', () async {
    final web = WebSession(dir);
    expect(await web.open('https://other.invalid/', player: false), isFalse);
    expect(web.handles('https://www.pornhub.com/'), isFalse);
    expect(web.handles('https://missav.ws.other.invalid/'), isFalse);
    expect(web.media, isNull);
  });

  test('quarantine bad sections, keep unrelated settings', () async {
    await settings.writeAsString(
      r'''{"site":11,"history":"[]","prefs":"{\"theme\":23,\"private\":true}","queries":"{\"0\":[2]}","quality1":"720p","preview":"no"}''',
    );
    final store = SettingsStore(settings);
    await store.read();
    expect(store.values, {'quality1': '720p', 'prefs': '{"private":true}'});
    expect(dir.listSync().length, 2);
  });
  test('failed writes notify once and can be retried', () async {
    final missing = Directory('${dir.path}/missing');
    int count = 0;
    final store = SettingsStore(
      File('${missing.path}/settings.json'),
      onFailure: () => count++,
    );
    await store.set('site', 1);
    expect(count, 1);
    await missing.create();
    await store.set('site', 1);
    expect(await store.file.exists(), isTrue);
  });
}
