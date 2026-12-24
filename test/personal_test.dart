import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil/catalog.dart';
import 'package:veil/library.dart';
import 'package:veil/main.dart';
import 'package:veil/prefs.dart';

void main() {
  const ma = 'https://missav.ws/dm13/cn/sample-123';
  const ph = 'https://www.pornhub.com/view_video.php?viewkey=abc';
  test('MissAV locale aliases, actress cards and legacy PH backups', () {
    final data = decodePage((
      tabUrl(1, 3),
      '<a href="/cn/actresses/A"><img alt="Alice"></a>',
    ));
    final a = data.entries.single;
    expect(a.title, 'Alice');
    final entries = Bookmark.read(
      jsonEncode([
        {'title': 'PH', 'url': ph},
        Bookmark.parse(ma, 'Demo')!.inFolder('A'),
        Bookmark.parse(a.url, a.title)!,
      ]),
    );
    expect(entries.map((b) => b.source), [0, 1, 1]);
    expect(entries.last.label, '演员');
    expect(entries[1].folder, 'A');
    expect(
      entries[1].key,
      Bookmark.parse('https://missav.ai/en/sample-123?test=1', '')!.key,
    );
    for (final url in [
      for (int i = 0; i < 4; i++) tabUrl(1, i),
      'https://missav.ws/cn/search/a-1',
      'https://missav.ws.invalid/cn/sample-123',
    ]) {
      expect(Bookmark.parse(url, ''), isNull);
    }
  });
  testWidgets(
    'personal tabs preserve filters and clear history only for selected source',
    (t) async {
      t.view.physicalSize = const Size(360, 720);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        bridge,
        (call) async => null,
      );
      saved.add(Bookmark.parse(ph, 'P item')!);
      for (final url in [ph, ma]) {
        final key = videoKey(url);
        history[key] = 5000;
        watched[key] = {
          'title': url == ph ? 'P seen' : 'M seen',
          'url': url,
          'date': 123456789,
          'pos': 5000,
          'duration': 10000,
        };
      }
      addTearDown(() {
        saved.clear();
        watched.clear();
        history.clear();
      });
      var loads = 0;
      Future<Catalog> load(String url) async {
        loads++;
        return Catalog(url, 'Demo')..entries.add(const TileData(ma, 'M item'));
      }

      await t.pumpWidget(MaterialApp(home: HomeTabs(homes[1], loader: load)));
      await t.pumpAndSettle();
      Future<void> tap(String label) async {
        await t.tap(find.text(label).last);
        await t.pumpAndSettle();
      }

      await t.tap(find.byIcon(Icons.bookmark_add_outlined));
      await t.pumpAndSettle();
      expect(saved.length, 2);
      await tap('收藏');
      expect(find.text('P item'), findsOneWidget);
      expect(find.text('MissAV · 视频'), findsOneWidget);
      await tap('MissAV');
      expect(find.text('P item'), findsNothing);
      await tap('历史');
      expect(find.text('P seen'), findsOneWidget);
      await tap('MissAV');
      expect(find.text('P seen'), findsNothing);
      expect(find.text('M seen'), findsOneWidget);
      await tap('清空');
      await tap('清空');
      expect(history.keys, ['abc']);
      expect(watched.keys, ['abc']);
      await tap('收藏');
      expect(find.text('P item'), findsNothing);
      expect(find.text('M item'), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(
        t.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        0,
      );
      expect(loads, 1);
      await tap('收藏');
      await tap('M item');
      expect(loads, 2);
      await t.pageBack();
      await t.pumpAndSettle();
      expect(find.text('个人收藏'), findsOneWidget);
      expect(find.text('P item'), findsNothing);
      await t.pumpWidget(const SizedBox());
    },
  );
}
