import 'package:veil/quality.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:veil/catalog.dart';
import 'package:veil/player.dart';
import 'package:veil/main.dart';

class LateDurationHost extends AndroidPlatform {
  final updates = StreamController<Duration>.broadcast();
  @override
  bool get desktop => true;
  @override
  Stream<Duration> durations(int playerId) => updates.stream;
  @override
  Future<void> save(String name, Object value) async {}
}

class FakeMedia extends VideoPlayerPlatform {
  Duration duration = const Duration(minutes: 2);
  late StreamController<VideoEvent> events;
  Duration position = const Duration(seconds: 5);
  int count = 0, disposed = 0;
  final volumes = <double>[];
  final plays = <int>[];
  final requests = <DataSource>[];
  final loops = <bool>[];
  final positions = <Duration>[];
  @override
  Future<void> init() async {}
  @override
  Future<int> create(DataSource dataSource) async {
    requests.add(dataSource);
    return ++count;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) {
    final stream = events = StreamController<VideoEvent>.broadcast();
    scheduleMicrotask(
      () => stream.add(
        VideoEvent(
          eventType: VideoEventType.initialized,
          duration: duration,
          size: const Size(640, 360),
        ),
      ),
    );
    return stream.stream;
  }

  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {
    volumes.add(volume);
  }

  @override
  Future<void> setLooping(int playerId, bool looping) async {
    loops.add(looping);
  }

  @override
  Future<void> play(int playerId) async {
    plays.add(playerId);
  }

  @override
  Future<void> pause(int playerId) async {}
  @override
  Future<void> dispose(int playerId) async {
    disposed++;
  }

  @override
  Future<Duration> getPosition(int playerId) async => position;
  @override
  Future<void> seekTo(int playerId, Duration position) async {
    positions.add(position);
  }

  @override
  Widget buildView(int playerId) => const SizedBox();
}

void main() {
  late FakeMedia media;
  setUp(() {
    media = FakeMedia();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(tracks, (call) async => null);
    VideoPlayerPlatform.instance = media;
  });
  testWidgets(
    'autoplay is muted, loops, stops on scroll and releases resources',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(
        MaterialApp(
          home: Reader(
            homes[0],
            loader: (url) async => Catalog(url, 'Grid')
              ..entries.addAll(
                List.generate(
                  30,
                  (i) => TileData(
                    '${homes[0]}view_video.php?viewkey=$i',
                    'Preview $i',
                    clip: 'https://example.com/$i.webm',
                  ),
                ),
              ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(media.requests.single.httpHeaders['Referer'], homes.first);
      expect(media.volumes.last, 0);
      expect(media.loops.last, true);
      expect(media.plays.length, 1);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -200));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        tester
            .widget<CustomScrollView>(find.byType(CustomScrollView))
            .controller!
            .offset,
        greaterThan(0),
      );
      expect(find.byType(ClipPreview), findsNothing);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      expect(media.disposed, 1);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('phone edge double taps and hardware arrows share jumps', (
    t,
  ) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      bridge,
      (call) async => null,
    );
    final page = Catalog('${homes[0]}view_video.php?viewkey=abc', 'Example')
      ..sources['720p'] = 'https://example.com/master.m3u8';
    await t.pumpWidget(MaterialApp(home: Scaffold(body: Movie(page, {}))));
    await t.pump();
    await t.pump();
    final bounds = t.getRect(find.byKey(const ValueKey('surface')));
    Future<void> twice(double x) async {
      final point = Offset(bounds.left + bounds.width * x, bounds.center.dy);
      await t.tapAt(point);
      await t.pump(const Duration(milliseconds: 80));
      await t.tapAt(point);
      await t.pump();
    }

    await twice(.85);
    expect(media.positions.last.inSeconds, 10);
    await twice(.15);
    expect(media.positions.last, Duration.zero);
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftRight);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftRight);
    expect(media.positions.last.inSeconds, 30);
    await t.pump(const Duration(milliseconds: 60));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
    'unknown length play never rewinds, explicit zero beats history',
    (t) async {
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final old = host;
      final late = LateDurationHost();
      host = late;
      addTearDown(() {
        host = old;
        late.updates.close();
      });
      media.duration = Duration.zero;
      final page = Catalog('${homes[0]}view_video.php?viewkey=abc', 'Example')
        ..sources['720p'] = 'https://example.com/master.m3u8';
      await t.pumpWidget(
        MaterialApp(home: Scaffold(body: Movie(page, {'abc': 30000}))),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      final movie = t.state<MovieState>(find.byType(Movie));
      expect(movie.video!.value.isCompleted, isFalse);
      await movie.restart();
      await movie.video!.pause();
      await movie.video!.play();
      expect(media.positions, isEmpty);
      late.updates.add(const Duration(minutes: 2));
      await t.pump();
      expect(media.positions, [Duration.zero]);
      expect(movie.resumedAt, isNull);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets('Android delayed timeline and repeated keys supersede resume', (
    t,
  ) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      bridge,
      (call) async => null,
    );
    var reads = 0;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(tracks, (
      call,
    ) async {
      if (call.method == 'duration') return ++reads > 1 ? 120000 : 0;
      return null;
    });
    media.duration = Duration.zero;
    final page = Catalog('${homes[0]}view_video.php?viewkey=abc', 'Example')
      ..sources['720p'] = 'https://example.com/master.m3u8';
    await t.pumpWidget(
      MaterialApp(home: Scaffold(body: Movie(page, {'abc': 11000}))),
    );
    await t.pump();
    await t.pump();
    await t.tap(find.byKey(const ValueKey('pending-timeline')));
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump(const Duration(milliseconds: 210));
    expect(find.text('获取时长后跳转'), findsOneWidget);
    expect(media.positions, isEmpty);
    await t.pump(const Duration(milliseconds: 210));
    expect(media.positions, [const Duration(seconds: 80)]);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('stale decoder samples expire or are released by confirmation', (
    t,
  ) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      bridge,
      (call) async => null,
    );
    final page = Catalog('${homes[0]}view_video.php?viewkey=abc', 'Example')
      ..sources['720p'] = 'https://example.com/test.mp4';
    await t.pumpWidget(MaterialApp(home: Scaffold(body: Movie(page, {}))));
    await t.pump();
    await t.pump();
    final c = t.state<MovieState>(find.byType(Movie)).video!;
    await c.pause();
    await c.seekTo(const Duration(seconds: 40));
    await t.pump(const Duration(milliseconds: 800));
    expect(await c.position, isNull);
    media.position = const Duration(seconds: 41);
    expect(await c.position, media.position);
    media.position = const Duration(seconds: 47);
    expect(await c.position, media.position);
    await c.seekTo(Duration.zero);
    expect(await c.position, isNull);
    await t.pump(const Duration(seconds: 4));
    expect(await c.position, media.position);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('denied stream offers one tap site player', (t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      bridge,
      (call) async => null,
    );
    var site = 0;
    final page = Catalog('${homes[0]}view_video.php?viewkey=abc', 'Example')
      ..sources['720p'] = 'https://example.com/master.m3u8';
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: Movie(page, {}, onSitePlayer: () => site++)),
      ),
    );
    await t.pump();
    await t.pump();
    media.events.addError(
      PlatformException(code: 'video', message: 'HTTP 403'),
    );
    await t.pump();
    await t.pump();
    await t.tap(find.textContaining('点击使用站点播放器'));
    expect(site, 1);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('late duration seeks once and keeps later playback position', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final old = host;
    final lateHost = LateDurationHost();
    host = lateHost;
    addTearDown(() {
      host = old;
      lateHost.updates.close();
    });
    media.duration = Duration.zero;
    final page = Catalog('${homes[0]}view_video.php?viewkey=abc', 'Example')
      ..sources['720p'] = 'https://example.com/master.m3u8';
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: Movie(page, {'abc': 12000}))),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(media.plays, [1]);
    expect(media.positions, isEmpty);
    lateHost.updates.add(const Duration(minutes: 2));
    await tester.pump();
    lateHost.updates.add(const Duration(minutes: 3));
    await tester.pump();
    expect(media.positions.where((p) => p.inSeconds == 12).length, 1);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('native playback resumes and writes progress', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      bridge,
      (call) async => null,
    );
    final progress = {'abc': 12000};
    final page = Catalog('${homes[0]}view_video.php?viewkey=abc', 'Example')
      ..sources['720p'] = 'https://example.com/master.m3u8';
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: Movie(page, progress))),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(media.requests.single.httpHeaders['Referer'], homes.first);
    expect(media.requests.single.formatHint, VideoFormat.hls);
    expect(media.positions.first, const Duration(seconds: 12));
    expect(media.plays, isNotEmpty);
    // The stale 5s sample must not overwrite the 12s resume point.
    final controller = tester.state<MovieState>(find.byType(Movie)).video!;
    expect(controller.target.inSeconds, 12);
    expect(controller.current, Duration.zero);
    expect(progress['abc'], 12000);
    media.position = const Duration(seconds: 12);
    await tester.pump(const Duration(milliseconds: 200));
    expect(controller.current.inSeconds, 12);
    media.position = const Duration(seconds: 14);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpWidget(const SizedBox());
    expect(progress['abc'], 14000);
  });
  testWidgets(
    'MissAV dynamic HLS plays with native player and progress defeats stale buffering',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      const address = 'https://missav.ws/cn/sample-123';
      const stream = 'https://media.surrit.com/sample/playlist.m3u8';
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(bridge, (
        call,
      ) async {
        if (call.method == 'resolve') {
          expect(call.arguments, address);
          return {'url': stream, 'agent': 'session-test'};
        }
        return null;
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Reader(
            address,
            loader: (url) async => Catalog(url, 'Sample')..video = true,
          ),
        ),
      );
      for (int i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
      expect(find.byType(Movie), findsOneWidget);
      expect(media.requests.single.uri, stream);
      expect(media.requests.single.formatHint, VideoFormat.hls);
      expect(media.requests.single.httpHeaders['Origin'], 'https://missav.ws');
      expect(media.requests.single.httpHeaders['User-Agent'], 'session-test');
      expect(media.plays, isNotEmpty);
      media.events.add(VideoEvent(eventType: VideoEventType.bufferingStart));
      await tester.pump();
      for (int i = 1; i <= 7; i++) {
        media.position = Duration(seconds: i);
        await tester.pump(const Duration(milliseconds: 550));
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsNothing);
      }
      await tester.pump(const Duration(milliseconds: 1500));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      media.position = const Duration(seconds: 8);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('select hotspot and jump to typed timestamp', (t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      bridge,
      (call) async => null,
    );
    final p = decodePage((
      '${homes[0]}view_video.php?viewkey=test',
      '''<video src="https://example.org/y.mp4"></video><script>{"hotspots":[1,2,10,2,1,1]}</script>''',
    ));
    await t.pumpWidget(MaterialApp(home: Scaffold(body: Movie(p, {}))));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('热点与时间跳转'));
    await t.pumpAndSettle();
    await t.tap(find.text('热度峰值 · 第 1 名'));
    await t.pumpAndSettle();
    expect(media.positions.last.inSeconds, 40);
    await t.tap(find.byTooltip('热点与时间跳转'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), '01:21');
    await t.tap(find.text('跳转'));
    await t.pumpAndSettle();
    expect(media.positions.last.inSeconds, 81);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets(
    'manual playback can return a native stream after automatic timeout',
    (t) async {
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(bridge, (
        call,
      ) async {
        if (call.method == 'resolve') return {'error': 'timeout'};
        if (call.method == 'sitePlayer') {
          return {
            'url': 'https://media.surrit.com/x/playlist.m3u8',
            'agent': 'WebView',
          };
        }
        return null;
      });
      await t.pumpWidget(
        MaterialApp(
          home: Reader(
            'https://missav.ws/cn/sample-666',
            loader: (url) async => Catalog(url, 'sample')..video = true,
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.textContaining('切换原生播放'), findsOneWidget);
      await t.tap(find.text('使用站点播放器'));
      await t.pumpAndSettle();
      expect(media.requests.single.formatHint, VideoFormat.hls);
      expect(media.plays, isNotEmpty);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'adaptive tracks change in place and remember only the active site',
    (t) async {
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      qualityPrefs.clear();
      final selected = <int>[];
      final saved = <String>[];
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(bridge, (
        call,
      ) async {
        if (call.method.startsWith('quality')) {
          saved.add('${call.method}=${call.arguments}');
        }
        return null;
      });
      var heights = [720, 360, 1080, 720];
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(tracks, (
        call,
      ) async {
        if (call.method == 'list') return heights;
        selected.add(call.arguments['height'] as int);
        return true;
      });
      Future<void> show(int id) async {
        final p = Catalog('https://missav.ws/cn/movie-$id', 'demo')
          ..video = true
          ..sources['自动'] = 'https://example.com/$id/master.m3u8';
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(body: Movie(p, {}, key: ValueKey(id))),
          ),
        );
        await t.pumpAndSettle();
      }

      Future<void> choose(String q) async {
        await t.tap(find.byKey(const ValueKey('quality')));
        await t.pumpAndSettle();
        await t.tap(find.text(q).last);
        await t.pumpAndSettle();
      }

      await show(1);
      await choose('1080p');
      expect(media.requests.length, 1);
      expect(selected, [1080]);
      expect(saved, ['quality1=1080p']);
      heights = [360, 720];
      await show(2);
      expect(selected.last, 720);
      expect(qualityPrefs, {1: '1080p'});
      heights = [480, 720, 1080];
      await show(3);
      expect(selected.last, 1080);
      await choose('自动');
      expect(selected.last, 0);
      expect(qualityPrefs, {1: '自动'});
      heights = [480];
      await show(4);
      expect(find.byKey(const ValueKey('quality')), findsNothing);
      expect(find.text('480p'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      qualityPrefs.clear();
    },
  );
  testWidgets(
    'PH separate urls start with saved resolution and preserve pause',
    (t) async {
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        bridge,
        (call) async => null,
      );
      qualityPrefs[0] = '1080p';
      final p = Catalog('${homes[0]}view_video.php?viewkey=test', 'demo')
        ..video = true
        ..sources.addAll({
          '720p': 'https://example.org/a.mp4',
          '1080p': 'https://example.org/b.mp4',
        });
      await t.pumpWidget(MaterialApp(home: Scaffold(body: Movie(p, {}))));
      await t.pumpAndSettle();
      expect(media.requests.single.uri, endsWith('b.mp4'));
      final state = t.state<MovieState>(find.byType(Movie));
      state.pause();
      await t.pump();
      await t.tap(find.byKey(const ValueKey('quality')));
      await t.pumpAndSettle();
      await t.tap(find.text('720p').last);
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pumpAndSettle();
      expect(media.requests.last.uri, endsWith('a.mp4'));
      expect(qualityPrefs[0], '720p');
      expect(media.plays.length, 1);
      await t.pumpWidget(const SizedBox());
      qualityPrefs.clear();
    },
  );
}
