import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil/adaptive.dart';
import 'package:veil/cache.dart';
import 'package:veil/catalog.dart';
import 'package:veil/list_filters.dart';
import 'package:veil/main.dart';
import 'package:veil/navigation.dart';
import 'package:veil/prefs.dart';
import 'package:veil/reader.dart' show ReaderState;
import 'package:veil/search.dart';
import 'package:veil/source_filter.dart';

class Desktop extends AndroidPlatform {
  @override
  bool get desktop => true;
  @override
  Future<void> save(String name, Object value) async {}
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const a = 'https://www.pornhub.com/channels/a';
  const b = 'https://www.pornhub.com/model/b';
  const c = 'https://missav.ws/cn/actresses/demo';
  final requests = <String>[];
  Future<Catalog> load(String url) async {
    requests.add(url);
    final p = Catalog(url, 'List')..persist = false;
    if (searchTerm(url) != null) {
      p.filters['${url.split('&').first}&o=mv'] = 'Most Viewed';
    }
    p.entries.addAll(
      List.generate(
        32,
        (i) => TileData('$url#item$i', 'Row $i', time: '15:00'),
      ),
    );
    return p;
  }

  ReaderState reader(WidgetTester t) =>
      t.state<ReaderState>(find.byType(Reader));
  Future<void> tap(WidgetTester t, Finder target) async {
    await t.ensureVisible(target);
    await t.tap(target);
    await t.pumpAndSettle();
  }

  Future<void> back(WidgetTester t) async {
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
  }

  Future<void> show(WidgetTester t, [String? url]) async {
    await t.pumpWidget(
      MaterialApp(home: HomeTabs(url ?? homes.first, loader: load)),
    );
    await t.pumpAndSettle();
  }

  setUp(() {
    catalogs.clear();
    autoplay = false;
    saved.clear();
    watched.clear();
    history.clear();
    prefs.clear();
    appLocked = false;
    forwardHistory.clear();
    incomingLinks.pending = null;
    requests.clear();
    host = AndroidPlatform();
    messenger.setMockMethodCallHandler(bridge, (_) async => null);
  });
  tearDown(() {
    host = AndroidPlatform();
    prefs.clear();
    appLocked = false;
    incomingLinks.pending = null;
    forwardHistory.clear();
  });

  testWidgets(
    'cross-site search follows its source and restores the original tab',
    (t) async {
      await show(t);
      final root = reader(t);
      root.scroll.jumpTo(310);
      await t.pumpAndSettle();
      await tap(t, find.byTooltip('搜索'));
      await t.enterText(find.byType(TextField), 'first');
      await tap(t, find.byTooltip('提交搜索'));
      await tap(t, find.byTooltip('搜索'));
      await tap(
        t,
        find.descendant(
          of: find.byType(SourceFilter),
          matching: find.text('MissAV'),
        ),
      );
      await t.enterText(find.byType(TextField), 'second');
      await tap(t, find.byTooltip('提交搜索'));
      expect(reader(t).site, 1);
      expect(find.text('热门'), findsOneWidget);
      expect(find.text('推荐'), findsNothing);
      await back(t);
      expect(reader(t), root);
      expect(root.scroll.offset, 310);
      expect(find.text('推荐'), findsOneWidget);
      await tap(t, find.byTooltip('更多'));
      await tap(t, find.text('前进'));
      expect(reader(t).site, 1);
      await tap(t, find.text('热门'));
      expect(requests.last, tabUrl(1, 1));
      await t.pumpWidget(const SizedBox());
    },
  );

  for (final desktop in [false, true]) {
    testWidgets(
      'edited search and both kinds of filters survive forward on ${desktop ? "desktop" : "Android"}',
      (t) async {
        if (desktop) host = Desktop();
        await show(t);
        for (final q in ['first', 'second']) {
          await tap(t, find.byTooltip('搜索'));
          await t.enterText(find.byType(TextField), q);
          await tap(t, find.byTooltip('提交搜索'));
        }
        final result = reader(t);
        expect(Navigator.of(result.context).canPop(), isFalse);
        expect(find.byType(AdaptiveShell), findsOneWidget);
        await tap(t, find.text('10 分钟以上'));
        await tap(t, find.text('筛选'));
        await tap(t, find.text('观看最多'));
        await tap(t, find.text('应用'));
        final edited = result.url;
        expect(searchTerm(edited), 'second');
        expect(Uri.parse(edited).queryParameters['o'], 'mv');
        expect(result.local, {LocalFilter.long});
        await back(t);
        expect(reader(t).url, homes.first);
        expect(forwardHistory.available, isTrue);
        if (desktop) {
          t.widget<DesktopButtons>(find.byType(DesktopButtons)).onForward();
          await t.pumpAndSettle();
        } else {
          await tap(t, find.byTooltip('更多'));
          await tap(t, find.text('前进'));
        }
        expect(requests.last, edited);
        expect(reader(t).url, edited);
        expect(reader(t).local, {LocalFilter.long});
        expect(forwardHistory.available, isFalse);
        await tap(t, find.text('重置'));
        expect(reader(t).url, searchUrl(0, 'second')!.toString());
        await t.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets(
    'browser links retain the parent page, scroll, and the navigation branch',
    (t) async {
      await show(t);
      final root = reader(t);
      root.scroll.jumpTo(580);
      await t.pumpAndSettle();
      root.open(a);
      await t.pumpAndSettle();
      final channel = reader(t);
      channel.scroll.jumpTo(330);
      await t.pumpAndSettle();
      incomingLinks.receive(b);
      await t.pumpAndSettle();
      expect(reader(t).url, b);
      incomingLinks.receive(b);
      incomingLinks.receive('https://bad.example.org/');
      await t.pumpAndSettle();
      expect(requests, [homes.first, a, b]);
      await back(t);
      expect(reader(t), same(channel));
      expect(channel.scroll.offset, 330);
      await back(t);
      expect(reader(t), same(root));
      expect(root.scroll.offset, 580);
      root.forward();
      await t.pumpAndSettle();
      expect(reader(t).url, a);
      reader(t).forward();
      await t.pumpAndSettle();
      expect(reader(t).url, b);
      await back(t);
      incomingLinks.receive(c);
      await t.pumpAndSettle();
      expect(reader(t).url, c);
      expect(forwardHistory.available, isFalse);
      await back(t);
      await back(t);
      await tap(t, find.text('推荐'));
      expect(forwardHistory.available, isFalse);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'cold link and intent while editing filters both have a predictable back target',
    (t) async {
      await show(t, a);
      expect(reader(t).url, a);
      await tap(t, find.text('筛选'));
      incomingLinks.receive(c);
      await t.pumpAndSettle();
      expect(reader(t).url, c);
      await back(t);
      expect(reader(t).url, a);
      expect(find.text('应用'), findsNothing);
      await back(t);
      expect(reader(t).url, homes.first);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'locked intent waits, private URLs do not enter the forward history',
    (t) async {
      await show(t);
      appLocked = true;
      incomingLinks.receive(c);
      await t.pumpAndSettle();
      expect(requests, [homes.first]);
      appLocked = false;
      incomingLinks.resume();
      await t.pumpAndSettle();
      expect(reader(t).url, c);
      await back(t);
      expect(forwardHistory.available, isTrue);
      setPrivateMode(true);
      expect(forwardHistory.available, isFalse);
      incomingLinks.receive(a);
      await t.pumpAndSettle();
      setPrivateMode(false);
      await back(t);
      expect(forwardHistory.available, isFalse);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'a home link into a different catalog opens an independent list',
    (t) async {
      await t.pumpWidget(
        MaterialApp(
          home: HomeTabs(
            homes.first,
            loader: (s) async {
              requests.add(s);
              final p = Catalog(s, 'Demo')
                ..entries.add(TileData('$s#test', 'Simple'));
              if (s == homes.first) p.next = '${homes.first}video?page=2';
              return p;
            },
          ),
        ),
      );
      await t.pumpAndSettle();
      final root = reader(t);
      expect(find.text('加载更多'), findsNothing);
      await tap(t, find.text('浏览全部视频'));
      expect(reader(t).url, '${homes.first}video');
      await back(t);
      expect(reader(t), same(root));
      expect(requests.length, 2);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'personal and content back targets preserve the original home position',
    (t) async {
      await show(t);
      final home = reader(t);
      home.scroll.jumpTo(523);
      await t.pumpAndSettle();
      await tap(t, find.text('推荐'));
      final recommended = reader(t);
      await tap(t, find.text('历史'));
      await t.enterText(find.byType(TextField), 'abc');
      await t.pumpAndSettle();
      await back(t);
      expect(find.text('观看历史'), findsOneWidget);
      await back(t);
      expect(reader(t), same(recommended));
      await back(t);
      expect(reader(t), same(home));
      expect(home.scroll.offset, 523);
      expect(requests.length, 2);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'history reached from a subpage stays under details and supports forward',
    (t) async {
      watched['b'] = {
        'title': 'Saved item',
        'url': b,
        'date': 123456789,
        'pos': 4000,
        'duration': 9000,
      };
      await show(t, a);
      await tap(t, find.byTooltip('更多'));
      await tap(t, find.text('观看历史'));
      await tap(t, find.text('Saved item'));
      expect(reader(t).url, b);
      await back(t);
      expect(find.text('观看历史'), findsOneWidget);
      await tap(t, find.byTooltip('前进'));
      expect(reader(t).url, b);
      await back(t);
      await t.enterText(find.byType(TextField), 'Saved');
      await t.pumpAndSettle();
      await back(t);
      expect(find.byType(TextField), findsOneWidget);
      await back(t);
      expect(reader(t).url, a);
      reader(t).forward();
      await t.pumpAndSettle();
      expect(find.text('观看历史'), findsOneWidget);
      expect(find.byTooltip('前进'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'editing an existing page in private mode prevents later forward disclosure',
    (t) async {
      await show(t, a);
      final page = reader(t);
      setPrivateMode(true);
      await page.applySelection((
        web: <String, String>{},
        local: {LocalFilter.long},
      ));
      await t.pumpAndSettle();
      setPrivateMode(false);
      await back(t);
      expect(forwardHistory.available, isFalse);
      await t.pumpWidget(const SizedBox());
    },
  );
}
