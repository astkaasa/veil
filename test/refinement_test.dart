import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:veil/cache.dart';
import 'package:veil/catalog.dart';
import 'package:veil/library.dart';
import 'package:veil/main.dart';
import 'package:veil/options.dart';
import 'package:veil/player.dart';
import 'package:veil/preview.dart';
import 'package:veil/prefs.dart';
import 'package:veil/quality.dart';
import 'package:veil/search.dart';
import 'player_test.dart' show FakeMedia;

class DelayedPlayer extends FakeMedia {
  @override
  Stream<VideoEvent> videoEventsFor(int playerId) {
    events = StreamController<VideoEvent>.broadcast();
    return events.stream;
  }

  void ready() {
    events.add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: const Duration(minutes: 3),
        size: const Size(640, 360),
      ),
    );
  }
}

void main() {
  const ph = 'https://www.pornhub.com/view_video.php?viewkey=one';
  const ma = 'https://missav.ws/dm13/cn/demo-020';
  const alias = 'https://missav.ai/en/demo-020?ref=x';
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final calls = <String>[];
  Map<String, dynamic> record(String url, String title, int ms) => {
    'title': title,
    'url': url,
    'date': 1000000,
    'duration': 90000,
    'pos': ms,
  };
  Catalog movie() => Catalog(ph, 'Item')
    ..video = true
    ..sources.addAll({
      '720p': 'https://example.org/a.mp4',
      '480p': 'https://example.org/b.mp4',
    });
  Future<void> tap(WidgetTester t, Finder find) async {
    await t.tap(find);
    await t.pumpAndSettle();
  }

  setUp(() {
    prefs.clear();
    queries.clear();
    saved.clear();
    watched.clear();
    history.clear();
    columns = 2;
    autoplay = true;
    qualityPrefs.clear();
    catalogs.clear();
    calls.clear();
    messenger.setMockMethodCallHandler(bridge, (c) async {
      calls.add(c.method);
      return null;
    });
    messenger.setMockMethodCallHandler(tracks, (_) async => null);
  });
  test('MissAV progress across languages and old domain aliases', () {
    watched[ma] = record(ma, 'Item', 14000);
    watched[alias] = record(alias, 'Latest', 22000)..['date'] = 2000000;
    final positions = {ma: 14000, alias: 22000, 'one': 15000};
    normalizePlayback(positions);
    expect(positions[videoKey(alias)], 22000);
    expect(watched[videoKey(ma)]['title'], 'Latest');
    expect(watched.length, 1);
    expect(positions['one'], 15000);
    expect(videoKey(ph), 'one');
    expect(Bookmark.parse(ma, 'M')!.key, videoKey(alias));
  });
  test('cover sizing buckets reuse decodes and bound memory', () {
    expect(coverWidth(162, 2), 384);
    expect(coverWidth(167, 2), 384);
    expect(coverWidth(360, 2), 768);
    expect(coverWidth(1200, 3), 960);
  });
  test(
    'no store stays out of memory, failed refresh leaves last usable result',
    () async {
      final cache = CatalogCache();
      int calls = 0;
      Future<Catalog> request(String url) async => Catalog(url, '${++calls}')
        ..persist = url != 'private'
        ..entries.add(const TileData(ph, 'A'));
      await cache.get('private', request);
      await cache.get('private', request);
      expect(calls, 2);
      await cache.get('list', request);
      await expectLater(
        cache.get(
          'list',
          (_) => Future<Catalog>.error(const FormatException()),
          refresh: true,
        ),
        throwsFormatException,
      );
      expect((await cache.get('list', request)).title, '3');
      expect(calls, 3);
    },
  );
  testWidgets(
    'long grids only register mounted preview overlays; reselect tabs stops preview',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(360, 720);
      addTearDown(t.view.reset);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final media = FakeMedia();
      VideoPlayerPlatform.instance = media;
      Future<Catalog> loader(String url) async => Catalog(url, 'Items')
        ..entries.addAll(
          List.generate(
            1000,
            (i) => TileData(
              '$ph$i',
              'Clip $i',
              clip: 'https://example.org/$i.webm',
            ),
          ),
        );
      await t.pumpWidget(MaterialApp(home: HomeTabs(homes[0], loader: loader)));
      await t.pumpAndSettle();
      final previews = t
          .widget<PreviewOverlay>(find.byType(PreviewOverlay).first)
          .focus;
      final scroll = t
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;
      int max = 0;
      for (int i = 1; i < 50; i++) {
        scroll.jumpTo(scroll.position.maxScrollExtent * i / 50);
        await t.pump(const Duration(milliseconds: 16));
        if (previews.mountedCount > max) max = previews.mountedCount;
      }
      expect(max, lessThan(28));
      debugPrint(
        '1000 entries, 49 scroll jumps, max registered preview overlays: $max',
      );
      await t.pump(const Duration(milliseconds: 400));
      await t.pump();
      expect(find.byType(ClipPreview), findsOneWidget);
      await tap(t, find.text('历史'));
      expect(find.byType(ClipPreview, skipOffstage: false), findsNothing);
      await t.pumpWidget(const SizedBox());
      expect(previews.mountedCount, 0);
    },
  );
  testWidgets(
    'manual refresh preserves list and pagination after network failure',
    (t) async {
      int n = 0;
      Future<Catalog> load(String url) async {
        if (++n == 2) throw const FormatException();
        return Catalog(url, 'List')
          ..entries.add(TileData('$ph$n', 'Item $n'))
          ..next = n == 1 ? '${homes[0]}?page=2' : '';
      }

      await t.pumpWidget(MaterialApp(home: Reader(homes[0], loader: load)));
      await t.pumpAndSettle();
      await t
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh();
      await t.pumpAndSettle();
      expect(find.text('刷新失败，已保留原列表'), findsOneWidget);
      expect(find.text('Item 1'), findsOneWidget);
      await tap(t, find.text('加载更多'));
      expect(find.text('Item 3'), findsOneWidget);
    },
  );
  testWidgets(
    'search suggestions follow site and hide private history and bookmarks',
    (t) async {
      recordSearch(0, 'demo old');
      watched['one'] = record(ph, 'demo watched', 9000);
      Widget app() => const MaterialApp(
        home: Scaffold(
          body: SiteSearch(
            site: 0,
            titles: ['demo first'],
            bookmarks: {
              0: ['demo A'],
              1: ['demo B'],
            },
          ),
        ),
      );
      await t.pumpWidget(app());
      await t.pumpAndSettle();
      await tap(t, find.byTooltip('删除此搜索记录'));
      expect(recent(0), isEmpty);
      await t.enterText(find.byType(TextField), 'demo');
      await t.pumpAndSettle();
      expect(find.text('demo A'), findsOneWidget);
      expect(find.text('demo watched'), findsOneWidget);
      expect(find.text('demo B'), findsNothing);
      await tap(t, find.text('MissAV'));
      expect(find.text('demo B'), findsOneWidget);
      expect(find.text('demo first'), findsNothing);
      expect(find.text('demo A'), findsNothing);
      prefs['private'] = true;
      await tap(t, find.text('Pornhub'));
      expect(find.text('demo A'), findsNothing);
      expect(find.text('demo watched'), findsNothing);
      await tap(t, find.byTooltip('清除搜索'));
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
    },
  );
  testWidgets('search can be edited without stacking more results routes', (
    t,
  ) async {
    final requests = <String>[];
    Future<Catalog> load(String url) async {
      requests.add(url);
      return Catalog(url, 'List')..entries.add(const TileData(ph, 'Result'));
    }

    await t.pumpWidget(MaterialApp(home: HomeTabs(homes[0], loader: load)));
    await t.pumpAndSettle();
    for (final item in ['alpha', 'bravo']) {
      await tap(t, find.byTooltip('搜索'));
      if (item == 'bravo') {
        expect(
          t.widget<TextField>(find.byType(TextField)).controller!.text,
          'alpha',
        );
      }
      await t.enterText(find.byType(TextField), item);
      await t.pumpAndSettle();
      await tap(t, find.byTooltip('提交搜索'));
    }
    expect(requests.length, 3);
    expect(searchTerm(requests.last), 'bravo');
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.byType(NavigationBar), findsOneWidget);
  });
  testWidgets(
    'batch begins empty, system back cancels and single removal can be undone',
    (t) async {
      saved.addAll([
        Bookmark.parse(ph, 'One')!.inFolder('Queue'),
        Bookmark.parse(ma, 'Two')!,
      ]);
      await t.pumpWidget(
        MaterialApp(
          home: HomeTabs(
            homes[0],
            loader: (url) async =>
                Catalog(url, 'List')..entries.add(const TileData(ph, 'Item')),
          ),
        ),
      );
      await t.pumpAndSettle();
      await tap(t, find.text('收藏'));
      await tap(t, find.byTooltip('批量管理'));
      expect(find.text('已选 0'), findsOneWidget);
      await tap(t, find.text('Two'));
      await tap(t, find.text('Pornhub'));
      expect(find.text('已选 0'), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text('个人收藏'), findsOneWidget);
      await tap(t, find.byTooltip('切换收藏夹'));
      await tap(t, find.widgetWithText(CheckedPopupMenuItem<int>, 'Queue'));
      expect(find.text('Queue'), findsOneWidget);
      await tap(t, find.byTooltip('移除收藏'));
      expect(saved.length, 1);
      await tap(t, find.text('撤销'));
      expect(saved.first.folder, 'Queue');
      expect(saved.length, 2);
      expect(calls.where((s) => s == 'store').length, 2);
    },
  );
  testWidgets('history filter limits deletions and undo restores progress', (
    t,
  ) async {
    watched['one'] = record(ph, 'First', 27000);
    watched[videoKey(ma)] = record(ma, 'Second', 90000);
    final positions = {'one': 27000};
    await t.pumpWidget(MaterialApp(home: WatchHistory(positions)));
    await t.pumpAndSettle();
    await tap(t, find.text('可续播'));
    expect(find.text('Second'), findsNothing);
    await tap(t, find.byTooltip('移除记录'));
    await tap(t, find.text('撤销'));
    expect(positions['one'], 27000);
    await tap(t, find.text('全部'));
    await t.enterText(find.byType(TextField), 'Second');
    await t.pumpAndSettle();
    await tap(t, find.text('移除结果'));
    await tap(t, find.text('移除'));
    expect(watched.keys, ['one']);
    expect(positions['one'], 27000);
  });
  testWidgets('leaving while initializing never starts background audio', (
    t,
  ) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final media = DelayedPlayer();
    VideoPlayerPlatform.instance = media;
    final data = movie();
    Widget app(bool active) => MaterialApp(
      home: Scaffold(body: Movie(data, history, active: active)),
    );
    await t.pumpWidget(app(true));
    await t.pump();
    await t.pumpWidget(app(false));
    media.ready();
    await t.pumpAndSettle();
    expect(media.plays, isEmpty);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets(
    'resuming offers restart and fullscreen quality and speed work while paused',
    (t) async {
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      messenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (c) async => null,
      );
      final media = FakeMedia();
      VideoPlayerPlatform.instance = media;
      history['one'] = 12000;
      media.position = const Duration(seconds: 12);
      await t.pumpWidget(
        MaterialApp(home: Scaffold(body: Movie(movie(), history))),
      );
      await t.pumpAndSettle();
      final state = t.state<MovieState>(find.byType(Movie));
      await t.pump(const Duration(milliseconds: 200));
      await t.pump();
      await tap(t, find.textContaining('从头播放'));
      expect(history['one'], 12000);
      media.position = Duration.zero;
      await t.pump(const Duration(milliseconds: 200));
      expect(media.positions.last, Duration.zero);
      expect(history.containsKey('one'), false);
      state.pause();
      await t.pumpAndSettle();
      await tap(t, find.byTooltip('全屏'));
      await tap(t, find.byTooltip('倍速与清晰度'));
      await tap(t, find.text('1.5×').last);
      expect(state.speed, 1.5);
      await tap(t, find.byTooltip('倍速与清晰度'));
      await t.tap(find.text('480p').last);
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pumpAndSettle();
      expect(state.quality, '480p');
      expect(state.video!.value.isPlaying, false);
      expect(state.video!.value.playbackSpeed, 1.5);
      await tap(t, find.byTooltip('退出全屏'));
      expect(find.byType(Movie), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'if primary initialization fails retry once without overwriting preferences',
    (t) async {
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final media = DelayedPlayer();
      VideoPlayerPlatform.instance = media;
      qualityPrefs[0] = '720p';
      await t.pumpWidget(
        MaterialApp(home: Scaffold(body: Movie(movie(), history))),
      );
      await t.pump();
      media.events.addError(
        PlatformException(code: 'VideoError', message: 'unavailable'),
      );
      await t.pump();
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pump();
      expect(media.requests.length, 2);
      media.ready();
      await t.pumpAndSettle();
      expect(t.state<MovieState>(find.byType(Movie)).quality, '480p');
      expect(media.plays.length, 1);
      expect(qualityPrefs[0], '720p');
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'dark small phone and scaled text tolerate tab changes, local filters and keyboard',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 600);
      t.platformDispatcher.textScaleFactorTestValue = 1.35;
      addTearDown(t.view.reset);
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      prefs['theme'] = 3;
      saved.add(Bookmark.parse(ma, 'Title')!.inFolder('Local'));
      watched['one'] = record(ph, 'Other', 31000);
      history['one'] = 31000;
      Future<Catalog> load(String url) async =>
          Catalog(url, 'Demo')
            ..entries.addAll(
              List.generate(
                10,
                (i) => TileData(
                  '$ph$i',
                  'A repeated long title that should wrap on Android',
                  author: 'channel',
                  time: '01:30:00',
                ),
              ),
            );
      await t.pumpWidget(Veil(homes[0], loader: load));
      await t.pumpAndSettle();
      await tap(t, find.text('收藏'));
      await t.enterText(find.byType(TextField), 'Title');
      t.view.viewInsets = const FakeViewPadding(bottom: 285);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      t.view.resetViewInsets();
      await t.pumpAndSettle();
      await tap(t, find.text('历史'));
      expect(find.text('Other'), findsOneWidget);
      await tap(t, find.text('首页'));
      await tap(t, find.byTooltip('更多'));
      await tap(t, find.text('无痕浏览'));
      expect(privateMode, isTrue);
      expect(calls, contains('secure'));
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'preview failure resets the manual preview button and allows retry',
    (t) async {
      autoplay = false;
      final media = DelayedPlayer();
      VideoPlayerPlatform.instance = media;
      await t.pumpWidget(
        MaterialApp(
          home: Reader(
            homes.first,
            loader: (url) async => Catalog(url, 'Test')
              ..entries.add(
                const TileData(ph, 'test', clip: 'https://example.org/1.webm'),
              ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('播放预览'));
      await t.pump();
      await t.pump();
      media.events.addError(
        PlatformException(
          code: 'VideoError',
          message: 'Video player had error loading the preview',
        ),
      );
      await t.pump();
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pumpAndSettle();
      expect(find.byTooltip('播放预览'), findsOneWidget);
      expect(find.textContaining('预览暂不可用'), findsOneWidget);
      expect(media.disposed, 1);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets('slow native track enumeration does not hold back playback', (
    t,
  ) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final media = FakeMedia();
    VideoPlayerPlatform.instance = media;
    final pending = Completer<List<int>>();
    messenger.setMockMethodCallHandler(tracks, (_) async => pending.future);
    final data = Catalog(ma, 'Movie')
      ..video = true
      ..sources['自动'] = 'https://example.org/test.m3u8';
    await t.pumpWidget(MaterialApp(home: Scaffold(body: Movie(data, history))));
    await t.pump(const Duration(milliseconds: 60));
    expect(media.plays.length, 1);
    pending.complete([360, 720]);
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('quality')), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
}
