import 'dart:io';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil/main.dart';
import 'package:veil/cache.dart';
import 'package:veil/catalog.dart';

void main() {
  setUp(() {
    catalogs.clear();
  });
  test(
    'persist only designated lists and clear them across restarts',
    () async {
      final d = await Directory.systemTemp.createTemp('veil-tabs');
      CatalogCache fresh() => CatalogCache()
        ..folder = d
        ..persistent.add(homes[0]);
      int visits = 0;
      Future<Catalog> load(String url) async => Catalog(url, '${++visits}')
        ..entries.add(TileData(url, 'test', clip: 'video'))
        ..next = 'more';
      final a = fresh();
      await a.get(homes[0], load);
      await a.get('search', load);
      await a.flush();
      final b = fresh();
      final p = await b.get(homes[0], load);
      expect(p.next, 'more');
      expect(p.entries.single.clip, 'video');
      expect(visits, 2);
      await b.get('search', load);
      expect(visits, 3);
      b.clear();
      await b.flush();
      expect(await d.exists(), false);
    },
  );
  test(
    'preview file cache hit does not need network and can be cleared',
    () async {
      final dir = await Directory.systemTemp.createTemp('veil-clips');
      PreviewFiles.dir = dir;
      final client = HttpClient();
      const url = 'https://example.org/preview.mp4';
      final f = PreviewFiles.file(url);
      await f.writeAsBytes([1, 2, 3]);
      expect((await PreviewFiles.load(url, homes[1], client))?.path, f.path);
      await PreviewFiles.clear();
      expect(await f.exists(), false);
      PreviewFiles.dir = null;
      client.close();
    },
  );
  testWidgets(
    'tab retains scroll and pagination, second tap scrolls up, site restores selected tab',
    (t) async {
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        bridge,
        (call) async => null,
      );
      final urls = <String>[];
      Future<Catalog> load(String url) async {
        urls.add(url);
        final p = Catalog(url, 'test');
        if (url == homes.first) p.next = '${homes[0]}?page=2';
        p.entries.addAll(
          List.generate(
            url == homes.first ? 2 : 32,
            (i) => TileData('$url#$i', 'item ${urls.length}-$i'),
          ),
        );
        return p;
      }

      await t.pumpWidget(
        MaterialApp(home: HomeTabs(homes.first, loader: load)),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('加载更多'));
      await t.pumpAndSettle();
      ScrollController scroll() =>
          t.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!;
      scroll().jumpTo(800);
      await t.pumpAndSettle();
      Future<void> choose(String label) async {
        await t.tap(find.text(label));
        await t.pumpAndSettle();
      }

      await choose('推荐');
      await choose('MissAV');
      await choose('Pornhub');
      expect(find.text('item 3-0'), findsOneWidget);
      await choose('首页');
      expect(scroll().offset, 800);
      expect(find.text('加载更多'), findsNothing);
      await choose('首页');
      expect(scroll().offset, 0);
      expect(urls.length, 4);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets('stale list stays visible until background result arrives', (
    t,
  ) async {
    final done = Completer<Catalog>();
    int n = 0;
    Future<Catalog> load(String url) async {
      if (n++ > 0) return done.future;
      return Catalog(url, 'test')
        ..fetched = DateTime.now().subtract(const Duration(hours: 1))
        ..entries.add(TileData(url, 'old'));
    }

    await t.pumpWidget(MaterialApp(home: HomeTabs(homes[0], loader: load)));
    await t.pumpAndSettle();
    expect(find.text('old'), findsOneWidget);
    done.complete(
      Catalog(homes[0], 'test')..entries.add(TileData(homes[0], 'new')),
    );
    await t.pumpAndSettle();
    expect(find.text('new'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
}
