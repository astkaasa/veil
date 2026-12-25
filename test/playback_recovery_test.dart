import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil/cache.dart';
import 'package:veil/catalog.dart';
import 'package:veil/player.dart';
import 'package:veil/prefs.dart';
import 'package:veil/quality.dart';
import 'package:veil/reader.dart';
import 'package:video_player/video_player.dart' show VideoPlayer;
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'player_test.dart' show FakeMedia, LateDurationHost;

class _Host extends LateDurationHost {
  String? stream;
  @override
  Future<Map<String, String>?> sitePlayer(String url) async =>
      stream == null ? null : {'url': stream!, 'agent': 'WebView'};

  @override
  Future<List<int>> heights(String url) async => [];
}

class _Order extends FakeMedia {
  final gate = Completer<void>();
  @override
  Future<void> seekTo(int playerId, Duration position) async {
    await super.seekTo(playerId, position);
    if (positions.length == 1) await gate.future;
  }
}

void main() {
  late _Host hostTest;
  late FakeMedia media;
  late Catalog page;
  late Map<String, int> hist;
  const known = Duration(minutes: 2);
  setUp(() {
    final before = host;
    host = hostTest = _Host();
    media = FakeMedia()
      ..duration = Duration.zero
      ..position = Duration.zero;
    VideoPlayerPlatform.instance = media;
    hist = {};
    catalogs.clear();
    page = Catalog('${homes.first}view_video.php?viewkey=clock', 'Audit')
      ..sources['720p'] = 'https://example.org/a.m3u8';
    addTearDown(() async {
      host = before;
      appLocked = false;
      prefs.clear();
      qualityPrefs.clear();
      watched.clear();
      await hostTest.updates.close();
    });
  });
  Future<MovieState> open(WidgetTester t, {bool active = true}) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: Movie(page, hist, active: active)),
      ),
    );
    await t.pump();
    await t.pump();
    return t.state<MovieState>(find.byType(Movie));
  }

  Future<void> move(WidgetTester t, int s) async {
    media.position = Duration(seconds: s);
    await t.pump(const Duration(milliseconds: 350));
    await t.pump();
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
  }

  testWidgets('A. older resume point survives seek timeout and late length', (
    t,
  ) async {
    hist['clock'] = 45000;
    await open(t);
    await move(t, 5);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump(const Duration(seconds: 9));
    await move(t, 14);
    hostTest.updates.add(known);
    await t.pump();
    expect(media.positions, [const Duration(seconds: 45)]);
    await close(t);
    expect(hist['clock'], 45000);
  });
  testWidgets('B. inactive page must not lose resume when length arrives', (
    t,
  ) async {
    hist['clock'] = 45000;
    await open(t);
    await move(t, 5);
    await open(t, active: false);
    hostTest.updates.add(known);
    await t.pump();
    expect(media.positions, isEmpty);
    await open(t);
    expect(media.positions, [const Duration(seconds: 45)]);
    await close(t);
    expect(hist['clock'], 45000);
  });
  testWidgets('C. switching URL quality preserves pending manual jump', (
    t,
  ) async {
    page.sources['480p'] = 'https://example.org/b.m3u8';
    final m = await open(t);
    await move(t, 5);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    unawaited(m.switchQuality('480p'));
    await t.pump();
    await t.runAsync(() => Future<void>.delayed(Duration.zero));
    await t.pump();
    await t.pump();
    expect(m.ready, isTrue);
    expect(m.quality, '480p');
    await t.pump();
    hostTest.updates.add(known);
    await t.pump();
    await close(t);
    expect(media.positions.map((p) => p.inSeconds).toList(), [15]);
  });
  testWidgets(
    'D. native error before first autosave retains last good position',
    (t) async {
      media.duration = known;
      await open(t);
      await move(t, 8);
      media.events.addError(
        PlatformException(code: 'video', message: 'HTTP 403'),
      );
      await t.pump();
      await t.pump();
      await close(t);
      expect(hist['clock'], 8000);
    },
  );
  testWidgets(
    'E. completed unknown-length video should not offer resume at end',
    (t) async {
      await open(t);
      await move(t, 37);
      media.events.add(VideoEvent(eventType: VideoEventType.completed));
      await t.pump();
      await t.pump();
      await close(t);
      expect(hist.containsKey('clock'), false);
      expect(completed(watched['clock']), isTrue);
    },
  );
  testWidgets(
    'F. late seek completion cannot overwrite newer target while paused',
    (t) async {
      final order = _Order()..duration = known;
      VideoPlayerPlatform.instance = media = order;
      final m = await open(t);
      final c = m.video!;
      await c.pause();
      final old = c.userSeek(const Duration(seconds: 20));
      await t.pump();
      await c.userSeek(const Duration(seconds: 70));
      order.gate.complete();
      await old;
      await t.pump(const Duration(seconds: 4));
      final p = c.current;
      await close(t);
      expect(p.inSeconds, 70);
      expect(media.positions.map((d) => d.inSeconds), [20, 70]);
    },
  );
  testWidgets(
    'provisional duration protects resume until corrected or manually overridden',
    (t) async {
      media.duration = const Duration(seconds: 10);
      hist['clock'] = 45000;
      final m = await open(t);
      await move(t, 5);
      m.remember();
      expect(hist['clock'], 45000);
      expect(media.positions, isEmpty);
      hostTest.updates.add(known);
      await t.pump();
      expect(media.positions.single.inSeconds, 45);
      await close(t);
    },
  );

  testWidgets(
    'manual seek beats a pending resume beyond provisional duration',
    (t) async {
      media.duration = const Duration(seconds: 10);
      hist['clock'] = 45000;
      final m = await open(t);
      await m.video!.userSeek(const Duration(seconds: 4));
      hostTest.updates.add(known);
      await t.pump();
      expect(media.positions.single.inSeconds, 4);
      await close(t);
      expect(hist['clock'], 4000);
    },
  );

  testWidgets('G. longer playlist updates a nonzero initial duration', (
    t,
  ) async {
    media.duration = const Duration(seconds: 10);
    final m = await open(t);
    hostTest.updates.add(known);
    await t.pump();
    final d = m.video!.value.duration;
    await close(t);
    expect(d, known);
  });
  testWidgets(
    'H. changing quality before duration does not replace pending resume',
    (t) async {
      hist['clock'] = 45000;
      page.sources['480p'] = 'https://example.org/b.m3u8';
      final m = await open(t);
      await move(t, 5);
      unawaited(m.switchQuality('480p'));
      await t.pump();
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pump();
      await t.pump();
      expect(m.ready, isTrue);
      expect(m.quality, '480p');
      await t.pump();
      hostTest.updates.add(known);
      await t.pump();
      await close(t);
      expect(media.positions.map((p) => p.inSeconds).toList(), [45]);
    },
  );
  testWidgets('I. rebuffer should show stall and allow pause', (t) async {
    media.duration = known;
    await open(t);
    await move(t, 7);
    media.events.add(VideoEvent(eventType: VideoEventType.bufferingStart));
    media.events.add(
      VideoEvent(
        eventType: VideoEventType.isPlayingStateUpdate,
        isPlaying: false,
      ),
    );
    await t.pump();
    await t.pump();
    await t.pump(const Duration(milliseconds: 2000));
    final spinning = find
        .byType(CircularProgressIndicator)
        .evaluate()
        .isNotEmpty;
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    await t.pump();
    final plays = media.plays.length;
    await close(t);
    expect([spinning, plays], [true, 1]);
  });
  testWidgets('J. init timeout releases native player', (t) async {
    VideoPlayerPlatform.instance = media = _Silent();
    final m = await open(t);
    await t.pump(Duration(seconds: 21));
    await t.pump();
    expect(m.failed, isTrue);
    // video_player awaits cancellation of its real platform event stream.
    await t.runAsync(() => Future<void>.delayed(Duration.zero));
    await t.pump();
    final disposed = media.disposed;
    await close(t);
    expect(disposed, 1);
  });
  testWidgets('K. Android duration available after 21 seconds', (t) async {
    host = AndroidPlatform();
    bool available = false;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      bridge,
      (c) async => null,
    );
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      tracks,
      (c) async => c.method == 'duration' ? (available ? 120000 : 0) : null,
    );
    final m = await open(t);
    for (int i = 0; i < 30; i++) {
      if (i == 21) available = true;
      await t.pump(Duration(seconds: 1));
    }
    final d = m.video!.value.duration;
    await close(t);
    expect(d, known);
  });
  testWidgets(
    'lock defers a pending jump without starting playback on unlock',
    (t) async {
      hist['clock'] = 45000;
      final m = await open(t);
      await move(t, 4);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      appLocked = true;
      m.pause();
      hostTest.updates.add(known);
      await t.pump();
      expect(media.positions, isEmpty);
      appLocked = false;
      await t.pump();
      expect(media.positions.single.inSeconds, 14);
      expect(media.plays, [1]);
      await close(t);
    },
  );

  testWidgets(
    'seekable Android timeline accepts explicit seconds before duration',
    (t) async {
      hist['clock'] = 45000;
      final targets = <int>[];
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(tracks, (
        call,
      ) async {
        if (call.method != 'seek') return null;
        targets.add(call.arguments['position'] as int);
        return true;
      });
      final m = await open(t);
      await move(t, 5);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pump();
      expect(targets, [15000]);
      expect(m.video!.current.inSeconds, 15);
      hostTest.updates.add(known);
      await t.pump();
      expect(media.positions, isEmpty);
      await close(t);
    },
  );

  testWidgets('paused decoder confirms a stationary keyframe over 6s away', (
    t,
  ) async {
    media.duration = known;
    final m = await open(t);
    final v = m.video!;
    await v.pause();
    await v.userSeek(const Duration(seconds: 50));
    media.position = const Duration(seconds: 41);
    await t.pump(const Duration(milliseconds: 750));
    expect(v.confirming, isFalse);
    expect(v.current, media.position);
    expect(v.value.isPlaying, isFalse);
    await close(t);
  });

  testWidgets('small seek ignores a stale origin and samples again at expiry', (
    t,
  ) async {
    media.duration = known;
    final v = (await open(t)).video!;
    await move(t, 20);
    await v.pause();
    await v.userSeek(const Duration(milliseconds: 20800));
    await t.pump(const Duration(milliseconds: 400));
    expect(v.confirming, isTrue);
    media.position = const Duration(milliseconds: 20200);
    await t.pump(const Duration(seconds: 3));
    expect(v.current, media.position);
    expect(v.confirming, isFalse);
    await close(t);
  });

  testWidgets(
    'expired jump across a quality change does not acquire another 8 seconds',
    (t) async {
      page.sources['480p'] = 'https://example.org/b.m3u8';
      final m = await open(t);
      m.video!.deferFraction(.5);
      await t.pump(const Duration(seconds: 6));
      unawaited(m.switchQuality('480p'));
      await t.pump();
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pump();
      await t.pump(const Duration(seconds: 3));
      expect(m.quality, '480p');
      expect(m.video!.seekUnavailable, isTrue);
      hostTest.updates.add(known);
      await t.pump();
      expect(media.positions, isEmpty);
      await close(t);
    },
  );

  testWidgets(
    'cached preview subscribes to file duration and releases it on exit',
    (t) async {
      const url = 'https://example.org/clip.mp4';
      final previous = PreviewFiles.dir;
      final dir = Directory.systemTemp.createTempSync('veil-preview-');
      PreviewFiles.dir = dir;
      addTearDown(() {
        PreviewFiles.dir = previous;
        dir.deleteSync(recursive: true);
      });
      final file = PreviewFiles.file(url)..writeAsBytesSync([1, 2, 3]);
      await t.pumpWidget(
        MaterialApp(home: ClipPreview(url, page: page.url, manual: true)),
      );
      for (int i = 0; media.requests.isEmpty && i < 20; ++i) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await t.pump();
      }
      await t.pump();
      expect(media.requests.single.sourceType, DataSourceType.file);
      expect(media.requests.single.uri, file.uri.toString());
      expect(hostTest.updates.hasListener, isTrue);
      hostTest.updates.add(known);
      await t.pump();
      expect(
        t
            .widget<VideoPlayer>(find.byType(VideoPlayer))
            .controller
            .value
            .duration,
        known,
      );
      await close(t);
      expect(hostTest.updates.hasListener, isFalse);
    },
  );

  testWidgets(
    'desktop session never forwards cookies or loops on the same denied URL',
    (t) async {
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      const url = 'https://missav.ws/cn/sample-777';
      const source = 'https://surrit.com/stream/playlist.m3u8';
      hostTest.stream = source;
      await t.pumpWidget(
        MaterialApp(
          home: Reader(
            url,
            loader: (address) async => Catalog(address, 'Demo')
              ..video = true
              ..agent = 'WebView'
              ..sources['自动'] = source,
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(
        media.requests.single.httpHeaders.keys.map((s) => s.toLowerCase()),
        isNot(contains('cookie')),
      );
      media.events.addError(
        PlatformException(code: 'video', message: 'HTTP 403'),
      );
      await t.pumpAndSettle();
      await t.tap(find.textContaining('点击使用站点播放器'));
      await t.pumpAndSettle();
      expect(media.requests.length, 1);
      expect(find.textContaining('需要站点会话'), findsOneWidget);
      await close(t);
    },
  );
}

class _Silent extends FakeMedia {
  @override
  Stream<VideoEvent> videoEventsFor(int id) {
    events = StreamController<VideoEvent>.broadcast();
    return events.stream;
  }
}
