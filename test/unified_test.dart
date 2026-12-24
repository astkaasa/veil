import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil/catalog.dart';
import 'package:veil/main.dart';
import 'package:veil/settings_recovery.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'settings corruption keeps good entries, privacy, opaque IDs and saved items',
    () {
      final data = <String, dynamic>{
        'site': -1,
        'preview': 1,
        'bookmarks': '[]',
        'prefs': '{"theme":99,"private":true,"lock":true}',
        'queries': '{"0":["a"],"1":false}',
        'history': '{"opaque[id":10,"bad":false}',
        'watched': '{',
      };
      expect(repairSettings(data), true);
      expect(jsonDecode(data['prefs']), {'private': true, 'lock': true});
      expect(jsonDecode(data['history']), {'opaque[id': 10});
      expect(jsonDecode(data['queries']), {
        '0': ['a'],
      });
      expect(data['bookmarks'], '[]');
      expect(data['site'], isNull);
      expect(repairSettings(data), false);
    },
  );
  test(
    'Android passes the shared main-player script at startup and clears via the bridge',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(bridge, (c) async {
        calls.add(c.method);
        if (c.method == 'init') {
          expect(c.arguments, contains('media===v'));
          expect(c.arguments, isNot(contains('performance.getEntries')));
          return {'history': 'bad', 'site': 1};
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(bridge, null));
      final android = AndroidPlatform();
      expect(await android.initialize(), {'site': 1});
      await android.clearSites();
      expect(calls, ['init', 'clearSites']);
    },
  );
  testWidgets('phone search leaves both app bar tabs intact', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 720);
    addTearDown(t.view.reset);
    await t.pumpWidget(
      Veil(
        homes.first,
        loader: (u) async =>
            Catalog(u, 'Home')..entries.add(TileData(u, 'Test')),
      ),
    );
    await t.pumpAndSettle();
    final labels = find.descendant(
      of: find.byType(AppBar),
      matching: find.text('MissAV'),
    );
    final before = t.getRect(labels);
    await t.tap(find.byTooltip('搜索'));
    await t.pumpAndSettle();
    expect(t.getRect(labels), before);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(t.getRect(labels), before);
    await t.pumpWidget(const SizedBox());
  });
}
