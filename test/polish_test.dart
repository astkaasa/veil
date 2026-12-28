import 'package:flutter/services.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil/prefs.dart';
import 'package:veil/options.dart';
import 'package:veil/cache.dart';
import 'package:veil/catalog.dart';
import 'package:veil/main.dart';
import 'package:veil/search.dart';
import 'package:veil/library.dart';
import 'package:veil/player.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'player_test.dart' show FakeMedia;

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final calls = <String>[];
  setUp(() {
    prefs.clear();
    watched.clear();
    queries.clear();
    catalogs.clear();
    calls.clear();
    messenger.setMockMethodCallHandler(bridge, (call) async {
      calls.add(call.method);
      if (call.method == 'unlock') return true;
      if (['brightness', 'volume'].contains(call.method)) return .4;
      return null;
    });
  });
  tearDown(() {
    prefs.clear();
    queries.clear();
    watched.clear();
    catalogs.clear();
  });
  test(
    'private browsing bypasses list cache and does not write queries',
    () async {
      int n = 0;
      Future<Catalog> load(String url) async =>
          Catalog(url, '${++n}')..entries.add(TileData(url, 'item'));
      prefs['private'] = true;
      recordSearch(0, 'test');
      expect(queries, isEmpty);
      await catalogs.get(homes.first, load);
      await catalogs.get(homes.first, load);
      expect(n, 2);
    },
  );
  testWidgets(
    'guard does not mount content until device unlock and relocks on return',
    (t) async {
      prefs['lock'] = true;
      await t.pumpWidget(
        const MaterialApp(
          home: PrivacyGate(Scaffold(body: Text('protected content'))),
        ),
      );
      expect(find.text('protected content'), findsNothing);
      await t.tap(find.text('解锁 Veil'));
      await t.pumpAndSettle();
      expect(find.text('protected content'), findsOneWidget);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(find.text('解锁 Veil'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    },
  );
  for (final nativeAt in [
    AppLifecycleState.paused,
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]) {
    testWidgets('no shield frame on PiP expansion at $nativeAt', (t) async {
      prefs['shield'] = true;
      await t.pumpWidget(const MaterialApp(home: PrivacyGate(SizedBox())));
      inPip.accept('VISIBLE');
      for (final state in [
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        t.binding.handleAppLifecycleStateChanged(state);
        if (state == nativeAt) inPip.accept('RESUMED');
        await t.pump();
        expect(find.byType(BackdropFilter), findsNothing, reason: '$state');
      }
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await t.pump();
      expect(find.byType(BackdropFilter), findsOneWidget);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('interrupted expansion shields immediately and locks on pause', (
    t,
  ) async {
    prefs['lock'] = true;
    await t.pumpWidget(const MaterialApp(home: PrivacyGate(SizedBox())));
    await t.tap(find.text('解锁 Veil'));
    await t.pumpAndSettle();
    inPip.accept('VISIBLE');
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    inPip.accept('RESUMED');
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pump();
    expect(find.byType(BackdropFilter), findsNothing);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    // Hidden disables frame scheduling. Inspect the pending privacy UI.
    t.binding.scheduleForcedFrame();
    await t.pump();
    expect(find.byType(BackdropFilter), findsOneWidget);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await t.pump();
    expect(appLocked, isTrue);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
    'PiP expansion keeps the gate unlocked but stop locks immediately',
    (t) async {
      prefs['lock'] = true;
      await t.pumpWidget(const MaterialApp(home: PrivacyGate(SizedBox())));
      await t.tap(find.text('解锁 Veil'));
      await t.pumpAndSettle();
      inPip.accept('VISIBLE');
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await t.pump();
      expect(appLocked, isFalse);
      await t.pump(const Duration(seconds: 2));
      inPip.accept('RESUMED');
      await t.pump();
      expect(appLocked, isFalse);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pump();
      expect(inPip.value, isFalse);
      expect(appLocked, isFalse);
      inPip.accept('VISIBLE');
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      inPip.accept('STOPPED');
      await t.pump();
      expect(appLocked, isTrue);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets('appearance, privacy and cache controls fit small phone', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 640);
    addTearDown(t.view.reset);
    await t.pumpWidget(const MaterialApp(home: Options()));
    await t.pumpAndSettle();
    await t.tap(find.text('跟随系统'));
    await t.pumpAndSettle();
    await t.tap(find.text('AMOLED 纯黑').last);
    await t.pumpAndSettle();
    expect(prefs['theme'], 3);
    await t.scrollUntilVisible(
      find.text('无痕浏览'),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await t.tap(find.text('无痕浏览'));
    await t.pumpAndSettle();
    expect(privateMode, true);
    expect(calls, contains('secure'));
    await t.scrollUntilVisible(
      find.text('预览缓存'),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await t.pumpAndSettle();
    expect(find.text('清理'), findsWidgets);
  });
  testWidgets('folder move and backup preserve existing links', (t) async {
    final items = [
      Bookmark.parse('${homes[0]}model/name', 'Example')!,
      Bookmark.parse('${homes[0]}channels/name', 'Feed')!,
    ];
    await t.pumpWidget(
      MaterialApp(
        home: Library(items: items, onRemove: items.remove),
      ),
    );
    await t.longPress(find.text('Example'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('全选筛选结果'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('移动到收藏夹'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).last, 'Weekend');
    await t.tap(find.text('新建并移动'));
    await t.pumpAndSettle();
    expect(Bookmark.read(jsonEncode(items)).map((b) => b.folder), [
      'Weekend',
      'Weekend',
    ]);
    expect(
      Bookmark.read(
        '[{"url":"https://other.org/model/test","title":"test"},null]',
      ),
      isEmpty,
    );
  });
  testWidgets('query suggestions and local search filtering', (t) async {
    recordSearch(0, 'Example');
    recordSearch(0, 'Example');
    expect(recent(0).length, 1);
    await t.pumpWidget(
      const MaterialApp(home: Scaffold(body: SiteSearch(site: 0))),
    );
    await t.enterText(find.byType(TextField), 'exa');
    await t.pumpAndSettle();
    expect(find.text('Example'), findsOneWidget);
    await t.pumpWidget(
      MaterialApp(
        home: Reader(
          searchUrl(0, 'test').toString(),
          loader: (url) async => Catalog(url, 'results')
            ..entries.addAll([
              TileData(
                '${homes.first}view_video.php?viewkey=1',
                'short',
                time: '1:13',
              ),
              TileData(
                '${homes.first}view_video.php?viewkey=2',
                'long',
                time: '11:20',
              ),
            ]),
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('10 分钟以上'));
    await t.pumpAndSettle();
    expect(find.text('short'), findsNothing);
    expect(find.text('long'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('native gestures hide controls, seek frame, boost and resume', (
    t,
  ) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final media = FakeMedia();
    VideoPlayerPlatform.instance = media;
    final movie =
        Catalog('${homes.first}view_video.php?viewkey=gesture', 'Watch')
          ..video = true
          ..sources.addAll({
            '720p': 'https://example.org/one.mp4',
            '480p': 'https://example.org/two.mp4',
          });
    await t.pumpWidget(MaterialApp(home: Scaffold(body: Movie(movie, {}))));
    await t.pumpAndSettle();
    final state = t.state<MovieState>(find.byType(Movie));
    expect(find.byTooltip('全屏'), findsOneWidget);
    await t.pump(const Duration(seconds: 4));
    expect(find.byTooltip('全屏'), findsNothing);
    const p = Offset(400, 200);
    await t.tapAt(p);
    await t.pump(const Duration(milliseconds: 450));
    await t.pump();
    expect(find.byTooltip('全屏'), findsOneWidget);
    final finger = await t.startGesture(p);
    await t.pump(const Duration(milliseconds: 700));
    expect(state.video!.value.playbackSpeed, 2);
    await finger.up();
    await t.pump();
    expect(state.video!.value.playbackSpeed, 1);
    final drag = await t.startGesture(p);
    await drag.moveBy(const Offset(30, 0));
    await drag.moveBy(const Offset(150, 0));
    await t.pump(const Duration(milliseconds: 250));
    expect(media.positions.last.inSeconds, greaterThan(10));
    await drag.up();
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    expect(state.video!.value.isPlaying, true);
    await t.tapAt(p);
    await t.pump(const Duration(milliseconds: 80));
    await t.tapAt(p);
    await t.pump();
    expect(state.video!.value.isPlaying, false);
    state.remember();
    expect(watched.containsKey('gesture'), true);
    await t.pump(const Duration(milliseconds: 350));
    final timeline = find.byKey(const ValueKey('timeline'));
    final bar = t.getRect(timeline).bottomCenter - const Offset(0, 20);
    final scrub = await t.startGesture(bar);
    await scrub.moveBy(const Offset(40, 0));
    await t.pump(const Duration(milliseconds: 300));
    await scrub.up();
    await t.pump(const Duration(milliseconds: 300));
    expect(state.video!.value.isPlaying, false);
    expect(media.positions.last.inSeconds, greaterThan(55));
    messenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => null,
    );
    await t.tap(find.byTooltip('全屏'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('锁定'));
    await t.pump();
    expect(find.byTooltip('解锁'), findsOneWidget);
    expect(find.byTooltip('退出全屏'), findsNothing);
    await t.tap(find.byTooltip('解锁'));
    await t.pump();
    await t.tap(find.byTooltip('画面比例'));
    await t.pump();
    expect(find.text('铺满裁切'), findsOneWidget);
    await t.dragFrom(const Offset(160, 300), const Offset(0, -130));
    await t.pump();
    await t.dragFrom(const Offset(640, 300), const Offset(0, -130));
    await t.pump();
    expect(calls, containsAll(['volume', 'brightness']));
    await t.tap(find.byTooltip('画中画'));
    await t.pump();
    expect(calls, contains('pip'));
    expect(inPip.value, false);
    await t.tap(find.byTooltip('退出全屏'));
    await t.pumpAndSettle();
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('daily watch history removal also forgets progress', (t) async {
    watched['first'] = {
      'url': '${homes.first}view_video.php?viewkey=first',
      'title': 'One',
      'duration': 120000,
      'pos': 30000,
      'date': DateTime.now().millisecondsSinceEpoch,
    };
    final progress = {'first': 30000};
    await t.pumpWidget(MaterialApp(home: WatchHistory(progress)));
    expect(find.text('今天'), findsOneWidget);
    expect(find.textContaining('25%'), findsOneWidget);
    await t.tap(find.byIcon(Icons.close));
    await t.pumpAndSettle();
    expect(progress, isEmpty);
    expect(watched, isEmpty);
    expect(calls, containsAll(['watched', 'history']));
  });
  testWidgets('limited preview honors volume, duration and privacy', (t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final media = FakeMedia();
    VideoPlayerPlatform.instance = media;
    prefs.addAll({'volume': 25, 'length': 5, 'private': true});
    bool finished = false;
    await t.pumpWidget(
      MaterialApp(
        home: ClipPreview(
          'https://example.org/preview.mp4',
          page: homes.first,
          onFinished: () => finished = true,
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(media.volumes.last, .25);
    await t.pump(const Duration(seconds: 6));
    expect(finished, true);
    final page =
        Catalog('${homes.first}view_video.php?viewkey=secret', 'Secret')
          ..video = true
          ..sources.addAll({
            '720p': 'https://example.org/a.mp4',
            '480p': 'https://example.org/b.mp4',
          });
    await t.pumpWidget(MaterialApp(home: Scaffold(body: Movie(page, {}))));
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 12));
    await t.pumpWidget(const SizedBox());
    expect(watched, isEmpty);
    expect(calls, isNot(contains('history')));
  });
}
