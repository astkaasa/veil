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
import 'package:veil/playback_controller.dart'
    show PlaybackController, PlaybackPhase, PlaybackView;
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'player_test.dart' show FakeMedia, LateDurationHost;

class _Host extends LateDurationHost {
  bool focused = true;
  @override
  bool get foreground => focused;
  Future<bool> Function(Duration)? direct;
  @override
  Future<bool> seekWithoutLength(int playerId, Duration to) =>
      direct?.call(to) ?? super.seekWithoutLength(playerId, to);
  String? stream;
  @override
  Future<Map<String, String>?> sitePlayer(String url) async =>
      stream == null ? null : {'url': stream!, 'agent': 'WebView'};

  @override
  Future<List<int>> heights(int playerId) async => [];
}

// Each replacement really starts at zero. No seek is acknowledged.
class _Frozen extends FakeMedia {
  @override
  Future<int> create(DataSource source) async {
    position = Duration.zero;
    return super.create(source);
  }

  @override
  Future<void> seekTo(int id, Duration p) async {
    positions.add(p);
    await Completer<void>().future;
  }
}

class _Order extends FakeMedia {
  final gate = Completer<void>();
  @override
  Future<void> seekTo(int playerId, Duration position) async {
    await super.seekTo(playerId, position);
    if (positions.length == 1) await gate.future;
    this.position = position;
  }
}

class _FailSeek extends FakeMedia {
  @override
  Future<void> seekTo(int id, Duration to) async {
    await super.seekTo(id, to);
    throw PlatformException(code: 'seek', message: 'unsupported');
  }
}

class _FailCreate extends FakeMedia {
  int attempts = 0;
  @override
  Future<int> create(DataSource source) async {
    if (++attempts == 1)
      throw PlatformException(code: 'init', message: 'failed to create');
    return super.create(source);
  }
}

class _DelayedCreate extends FakeMedia {
  final first = Completer<void>();
  final released = <int>[];
  @override
  Future<int> create(DataSource source) async {
    final id = await super.create(source);
    if (id == 1) await first.future;
    return id;
  }

  @override
  Future<void> dispose(int playerId) async => released.add(playerId);
}

void main() {
  late _Host hostTest;
  late FakeMedia media;
  late Catalog page;
  late Map<String, int> hist;
  const known = Duration(minutes: 2);
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(tracks, (_) async => null);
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

  for (final mode in ['auto', 'manual', 'background', 'progress']) {
    testWidgets(
      'blocked replacement keeps checkpoint and bounds retries ($mode)',
      (t) async {
        VideoPlayerPlatform.instance = media = _Frozen()..duration = known;
        final m = await open(t);
        await move(t, 45);
        if (mode != 'progress') await m.video!.pause();
        m.remember();
        expect(hist['clock'], 45000);
        unawaited(m.video!.userSeek(const Duration(seconds: 70)));
        await t.pump(const Duration(milliseconds: 3100));
        if (mode == 'manual') {
          await t.pump(const Duration(milliseconds: 300));
          await t.tap(find.text('重新加载'));
          await t.pump();
        } else {
          await t.pump(const Duration(milliseconds: 8100));
        }
        await t.pump(const Duration(milliseconds: 3100));
        await t.pump();
        expect(m.ready, isTrue);
        expect(m.video!.current, Duration.zero);
        expect(m.video!.playing, mode == 'progress');
        if (mode == 'progress') await move(t, 5);
        if (mode == 'background')
          m.didChangeAppLifecycleState(AppLifecycleState.hidden);
        await t.pump(const Duration(seconds: 20));
        await close(t);
        expect(media.count, 2);
        expect(media.positions.map((p) => p.inSeconds), [70, 70]);
        expect(hist['clock'], 45000);
        expect(watched['clock']['pos'], 45000);
      },
    );
  }

  testWidgets('PiP remains active through hidden and paused until exit', (
    t,
  ) async {
    media.duration = known;
    final m = await open(t);
    inPip.value = true;
    addTearDown(() => inPip.value = false);
    for (final state in [AppLifecycleState.hidden, AppLifecycleState.paused]) {
      t.binding.handleAppLifecycleStateChanged(state);
      await t.pump();
      expect(m.video!.playing, isTrue);
    }
    inPip.value = false;
    inPip.stopped();
    await t.pump();
    expect(m.video!.playing, isFalse);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await close(t);
  });

  for (final state in [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
  ]) {
    testWidgets('PiP exit without stop is bounded in ${state.name}', (t) async {
      final m = await open(t);
      addTearDown(() {
        inPip.stopped();
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      });
      inPip.value = true;
      t.binding.handleAppLifecycleStateChanged(state);
      await t.pump(const Duration(seconds: 2));
      expect(m.video!.playing, isTrue);
      inPip.value = false;
      await t.pump(const Duration(milliseconds: 900));
      expect(m.video!.playing, isTrue);
      inPip.value = false; // Duplicate mode callback cannot restart the timer.
      await t.pump(const Duration(milliseconds: 100));
      expect(inPip.value, isFalse);
      expect(m.video!.playing, isFalse);
      expect(m.keepingAwake, isFalse);
      inPip.stopped();
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pump();
      expect(m.video!.playing, isFalse);
      await close(t);
    });
  }

  testWidgets('PiP reentry cancels the pending exit', (t) async {
    final m = await open(t);
    inPip.value = true;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    inPip.value = false;
    await t.pump(const Duration(milliseconds: 700));
    inPip.value = true;
    await t.pump(const Duration(seconds: 2));
    expect(inPip.value, isTrue);
    expect(m.video!.playing, isTrue);
    inPip.value = false;
    await t.pump(const Duration(milliseconds: 900));
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump(const Duration(seconds: 2));
    expect(inPip.value, isFalse);
    expect(m.video!.playing, isTrue);
    expect(media.plays, [1]);
    await close(t);
  });

  for (final exitFirst in [true, false]) {
    testWidgets('return from PiP keeps playback intent, exitFirst=$exitFirst', (
      t,
    ) async {
      media.duration = known;
      final m = await open(t);
      inPip.value = true;
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      expect(m.video!.playing, isTrue);
      if (exitFirst) inPip.value = false;
      await t.pump(const Duration(milliseconds: 60));
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      inPip.value = false;
      await t.pump(const Duration(seconds: 1));
      expect(m.video!.playing, isTrue);
      expect(media.plays, [1]);
      await m.video!.pause();
      inPip.value = true;
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      inPip.value = false;
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pump(const Duration(seconds: 1));
      expect(m.video!.playing, isFalse);
      expect(media.plays, [1]);
      await close(t);
    });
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
      final newest = c.userSeek(const Duration(seconds: 70));
      expect(media.positions, [const Duration(seconds: 20)]);
      order.gate.complete();
      await Future.wait([old, newest]);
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
      expect(hist['clock'], 45000);
      await move(t, 4);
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
      expect(m.video!.target.inSeconds, 15);
      expect(m.video!.current.inSeconds, 5);
      await move(t, 15);
      expect(m.video!.current.inSeconds, 15);
      hostTest.updates.add(known);
      await t.pump();
      expect(media.positions, isEmpty);
      await close(t);
    },
  );

  testWidgets('blocked seek waits for foreground before replacing player', (
    t,
  ) async {
    final o = _Order()..duration = known;
    VideoPlayerPlatform.instance = media = o;
    final movie = await open(t);
    final old = movie.video!;
    unawaited(old.userSeek(const Duration(seconds: 35)));
    await t.pump(const Duration(milliseconds: 3100));
    hostTest.focused = false;
    movie.pause();
    await t.pump(const Duration(seconds: 10));
    expect(o.count, 1);
    hostTest.focused = true;
    await old.prepare();
    await t.pump();
    expect(o.count, 2);
    expect(o.positions.map((p) => p.inSeconds), [35, 35]);
    expect(movie.video!.playing, isFalse);
    o.gate.complete();
    await close(t);
  });
  testWidgets(
    'blocked paused seek migrates latest target to one fresh handle',
    (t) async {
      final o = _Order()..duration = known;
      VideoPlayerPlatform.instance = media = o;
      final movie = await open(t);
      final old = movie.video!;
      await old.pause();
      unawaited(old.userSeek(const Duration(seconds: 35)));
      await t.pump(const Duration(milliseconds: 3100));
      await old.userSeek(const Duration(seconds: 60));
      await t.pump(const Duration(seconds: 9));
      await t.pump();
      expect(o.count, 2);
      expect(o.disposed, 1);
      expect(o.positions.map((p) => p.inSeconds), [35, 60]);
      expect(movie.video!.playing, isFalse);
      expect(movie.video!.current.inSeconds, 60);
      o.gate.complete();
      await t.pump();
      expect(movie.video!.current.inSeconds, 60);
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
    'late duration after a quality change waits for unlock and resumes once',
    (t) async {
      hist['clock'] = 45000;
      page.sources['480p'] = 'https://example.org/b.m3u8';
      final m = await open(t);
      m.video!.deferFraction(.5);
      await t.pump(const Duration(seconds: 6));
      await m.switchQuality('480p');
      expect(m.quality, '480p');
      m.pause();
      appLocked = true;
      await t.pump(const Duration(seconds: 3));
      hostTest.updates.add(known);
      await t.pump();
      expect(media.positions, isEmpty);
      appLocked = false;
      await t.pump();
      expect(media.positions, [const Duration(seconds: 45)]);
      expect(m.video!.playing, isFalse);
      await move(t, 45);
      await m.video!.prepare();
      expect(media.positions.length, 1);
      await close(t);
    },
  );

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
            .widget<PlaybackView>(find.byType(PlaybackView))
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
  testWidgets(
    'PiP inactive transition preserves playback and hidden stops it',
    (t) async {
      media.duration = known;
      final m = await open(t);
      inPip.value = true;
      addTearDown(() => inPip.value = false);
      m.didChangeAppLifecycleState(AppLifecycleState.inactive);
      await move(t, 6);
      expect(m.video!.playing, isTrue);
      expect(m.video!.current.inSeconds, 6);
      inPip.value = false;
      m.didChangeAppLifecycleState(AppLifecycleState.hidden);
      await t.pump();
      expect(m.video!.playing, isFalse);
      await close(t);
    },
  );

  testWidgets('chapter time can jump without a reported duration', (t) async {
    final direct = <Duration>[];
    hostTest.direct = (to) async {
      direct.add(to);
      media.position = to;
      return true;
    };
    final m = await open(t);
    await t.tap(find.byTooltip('热点与时间跳转'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), '00:17');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pumpAndSettle();
    await t.pump(const Duration(milliseconds: 300));
    expect(direct, [const Duration(seconds: 17)]);
    expect(m.video!.current.inSeconds, 17);
    await close(t);
  });

  const oldPoint = Duration(seconds: 45);
  testWidgets('native rejects saved seek, exit before old point', (t) async {
    VideoPlayerPlatform.instance = media = _FailSeek()..duration = known;
    hist['clock'] = 45000;
    final m = await open(t);
    expect(m.ready, isTrue);
    expect(find.textContaining('跳转失败'), findsOneWidget);
    await move(t, 6);
    await close(t);
    expect(hist['clock'], 45000);
  });
  testWidgets('block first seek, then newest target and autosave', (t) async {
    final o = _Order()..duration = known;
    VideoPlayerPlatform.instance = media = o;
    final m = await open(t);
    final v = m.video!;
    await move(t, 8);
    await v.pause();
    final slow = v.userSeek(const Duration(seconds: 20));
    await t.pump();
    unawaited(v.userSeek(const Duration(seconds: 70)));
    await t.pump(const Duration(seconds: 10));
    expect(v.phase, PlaybackPhase.ready);
    expect(v.seeks.recovering, isTrue);
    expect(v.confirming, isFalse);
    expect(v.value.hasError, isFalse);
    expect(hist['clock'], 8000);
    o.gate.complete();
    await slow;
    await t.pump();
    expect(v.seeks.recovering, isFalse);
    await t.pump(const Duration(milliseconds: 500));
    expect(v.current.inSeconds, 70);
    await close(t);
    expect(media.positions.map((p) => p.inSeconds), [20, 70]);
    expect(hist['clock'], 70000);
  });
  testWidgets('paused decoder acknowledges but stays at origin', (t) async {
    media.duration = known;
    final m = await open(t);
    await move(t, 12);
    final v = m.video!;
    await v.pause();
    await v.userSeek(oldPoint);
    await t.pump(const Duration(seconds: 4));
    expect(v.target, media.position);
    expect(v.current, const Duration(seconds: 12));
    await close(t);
    expect(hist['clock'], 12000);
  });
  testWidgets(
    'short provisional duration reached before correction without EOF',
    (t) async {
      hist['clock'] = 45000;
      media.duration = const Duration(seconds: 10);
      final m = await open(t);
      await move(t, 10);
      expect(m.video!.value.isCompleted, isFalse);
      expect(hist['clock'], 45000);
      hostTest.updates.add(known);
      await t.pump();
      await close(t);
      expect(media.positions, [oldPoint]);
    },
  );
  testWidgets('desktop regain window focus after load then manually play', (
    t,
  ) async {
    hist['clock'] = 45000;
    media.duration = known;
    hostTest.focused = false;
    final m = await open(t);
    expect(media.plays, isEmpty);
    hostTest.focused = true;
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    await t.pump();
    await move(t, 6);
    expect(m.video!.playing, isTrue);
    await close(t);
    expect(media.positions, [oldPoint]);
  });
  testWidgets('unknown duration seek accepted just after metadata arrived', (
    t,
  ) async {
    final gate = Completer<bool>();
    final direct = <Duration>[];
    hostTest.direct = (to) {
      direct.add(to);
      return gate.future;
    };
    final m = await open(t);
    await move(t, 5);
    final sent = m.video!.userSeek(oldPoint);
    await t.pump();
    hostTest.updates.add(known);
    await t.pump();
    gate.complete(true);
    await sent;
    await close(t);
    expect([...direct, ...media.positions], [oldPoint]);
  });
  testWidgets(
    'first platform create throws before initialized with fallback quality',
    (t) async {
      final f = _FailCreate()..duration = known;
      VideoPlayerPlatform.instance = media = f;
      page.sources['480p'] = 'https://example.org/b.m3u8';
      final m = await open(t);
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pump(const Duration(seconds: 45));
      expect(f.attempts, 2);
      expect(m.quality, '480p');
      expect(m.ready, isTrue);
      expect(m.failed, isFalse);
      await close(t);
    },
  );
  testWidgets(
    'manual seek to unknown-length stream that becomes seekable after timeout',
    (t) async {
      var calls = 0;
      var supported = false;
      hostTest.direct = (to) async {
        calls++;
        return supported;
      };
      final m = await open(t);
      await m.video!.userSeek(oldPoint);
      await t.pump(const Duration(seconds: 9));
      expect(m.video!.seekUnavailable, isTrue);
      supported = true;
      await m.video!.userSeek(const Duration(seconds: 17));
      await close(t);
      expect(calls, 2);
    },
  );
  testWidgets(
    'pause after unknown length direct seek then replay while history exists',
    (t) async {
      hist['clock'] = 45000;
      hostTest.direct = (to) async => true;
      final m = await open(t);
      await move(t, 8);
      await m.video!.pause();
      await m.video!.userSeek(const Duration(seconds: 25));
      await t.pump(const Duration(seconds: 4));
      hostTest.updates.add(known);
      await t.pump();
      await m.video!.play();
      expect(media.positions, isEmpty);
      await close(t);
      expect(hist['clock'], 45000);
    },
  );
  testWidgets('completion with unknown length then late metadata', (t) async {
    await open(t);
    await move(t, 37);
    media.events.add(VideoEvent(eventType: VideoEventType.completed));
    await t.pump();
    await t.pump();
    expect(completed(watched['clock']), isTrue);
    hostTest.updates.add(known);
    await t.pump();
    await close(t);
    expect(completed(watched['clock']), isTrue);
    expect(hist.containsKey('clock'), isFalse);
  });

  testWidgets('drag waits for the final native seek before resuming', (
    t,
  ) async {
    final o = _Order()..duration = known;
    VideoPlayerPlatform.instance = media = o;
    final m = await open(t);
    final slider = t.getRect(find.byType(LinearProgressIndicator).last);
    final g = await t.startGesture(Offset(slider.left + 10, slider.center.dy));
    await g.moveBy(Offset(slider.width * .25, 0));
    await t.pump(const Duration(milliseconds: 250));
    await g.moveBy(Offset(slider.width * .25, 0));
    await g.up();
    await t.pump();
    expect(m.video!.playing, isFalse);
    expect(o.plays, [1]);
    expect(o.positions.length, 1);
    o.gate.complete();
    await t.pump();
    expect(m.video!.playing, isTrue);
    expect(o.plays, [1, 1]);
    expect(o.positions.length, 2);
    expect(o.positions.last, greaterThan(o.positions.first));
    await close(t);
  });
  testWidgets('rebuffer flag and play intent preserve screen while waiting', (
    t,
  ) async {
    media.duration = known;
    final m = await open(t);
    await move(t, 6);
    media.events.add(VideoEvent(eventType: VideoEventType.bufferingStart));
    media.events.add(
      VideoEvent(
        eventType: VideoEventType.isPlayingStateUpdate,
        isPlaying: false,
      ),
    );
    await t.pump();
    await t.pump();
    await t.pump(const Duration(seconds: 2));
    expect(m.keepingAwake, isTrue);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await t.pump(const Duration(seconds: 31));
    expect(m.keepingAwake, isFalse);
    await close(t);
  });

  for (final key in [LogicalKeyboardKey.escape, LogicalKeyboardKey.keyF]) {
    testWidgets('fullscreen runtime error then ${key.keyLabel}', (t) async {
      media.duration = known;
      final m = await open(t);
      await m.video!.pause();
      await t.sendKeyEvent(LogicalKeyboardKey.keyF);
      await t.pumpAndSettle();
      expect(m.fullRoute, isNotNull);
      media.events.addError(
        PlatformException(code: 'video', message: 'network'),
      );
      await t.pumpAndSettle();
      await t.sendKeyEvent(key);
      await t.pumpAndSettle();
      expect(m.fullRoute, isNull);
      await close(t);
    });
  }
  testWidgets(
    'keyboard accepts later seek while a direct durationless seek has not finished',
    (t) async {
      final gate = Completer<void>();
      final landed = <Duration>[];
      hostTest.direct = (to) async {
        if (to == const Duration(seconds: 10)) await gate.future;
        landed.add(to);
        media.position = to;
        return true;
      };
      final m = await open(t);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pump();
      gate.complete();
      await t.pump(const Duration(seconds: 5));
      expect(landed.map((d) => d.inSeconds), [10, 20]);
      expect(m.video!.current, media.position);
      await close(t);
      expect(media.position.inSeconds, 20);
    },
  );

  testWidgets('late creation releases only the old handle after fallback', (
    t,
  ) async {
    final f = _DelayedCreate();
    VideoPlayerPlatform.instance = media = f;
    page.sources['480p'] = 'https://example.org/b.m3u8';
    final m = await open(t);
    final first = m.video!;
    await t.pump(const Duration(seconds: 21));
    expect(first.phase, PlaybackPhase.disposed);
    expect(m.quality, '480p');
    expect(m.video!.playerId, 2);
    expect(f.plays, [2]);
    f.first.complete();
    await t.pump();
    expect(f.released, [1]);
    expect(m.video!.playing, isTrue);
    await close(t);
    expect(f.released, [1, 2]);
  });

  testWidgets('two controllers for one URL address their own native handles', (
    t,
  ) async {
    final seen = <(String, int, bool)>[];
    host = AndroidPlatform();
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(tracks, (
      call,
    ) async {
      seen.add((
        call.method,
        call.arguments['playerId'] as int,
        call.arguments.containsKey('uri') as bool,
      ));
      return switch (call.method) {
        'duration' => 90000,
        'list' => [360, 720],
        _ => true,
      };
    });
    final url = Uri.parse(page.sources.values.single);
    final first = PlaybackController(url);
    final second = PlaybackController(url);
    await Future.wait([first.initialize(), second.initialize()]);
    expect(first.playerId, 1);
    expect(second.playerId, 2);
    first.watchLength();
    await t.pump();
    await second.userSeek(const Duration(seconds: 8));
    expect(await trackChoices(first.playerId), ['720p', '360p']);
    expect(await selectTrack(second.playerId, '720p'), isTrue);
    await t.pump(const Duration(milliseconds: 210));
    await t.pump();
    expect(seen, [
      ('seek', 2, false),
      ('list', 1, false),
      ('select', 2, false),
      ('duration', 1, false),
    ]);
    expect(first.value.duration, const Duration(seconds: 90));
    expect(second.lengthKnown, isFalse);
    await first.dispose();
    await second.dispose();
  });
}

class _Silent extends FakeMedia {
  @override
  Stream<VideoEvent> videoEventsFor(int id) {
    events = StreamController<VideoEvent>.broadcast();
    return events.stream;
  }
}
