import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil/catalog.dart';
import 'package:veil/highlights.dart';
import 'package:veil/player.dart';
import 'package:veil/playback_controller.dart' show PlaybackView;
import 'package:veil/prefs.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'player_test.dart' show FakeMedia, LateDurationHost;

class _Host extends LateDurationHost {
  final modes = <bool>[];
  @override
  Future<void> fullscreen(bool enabled) async => modes.add(enabled);
  @override
  Future<List<int>> heights(int playerId) async => [];
}

void main() {
  late _Host platform;
  late FakeMedia media;
  late Catalog page;
  late Map<String, int> history;
  late int siteOpens;
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(tracks, (_) async => null);
    final previous = host;
    host = platform = _Host();
    addTearDown(() async {
      host = previous;
      await platform.updates.close();
      watched.clear();
      prefs.clear();
    });
    media = FakeMedia()
      ..duration = Duration.zero
      ..position = Duration.zero;
    VideoPlayerPlatform.instance = media;
    page = Catalog('${homes[0]}view_video.php?viewkey=clock', 'Clock')
      ..sources['720p'] = 'https://example.com/playlist.m3u8';
    siteOpens = 0;
    history = {};
  });

  Future<MovieState> open(WidgetTester t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Movie(page, history, onSitePlayer: () => siteOpens++),
        ),
      ),
    );
    await t.pump();
    await t.pump();
    return t.state<MovieState>(find.byType(Movie));
  }

  Future<void> advance(WidgetTester t, int seconds) async {
    media.position = Duration(seconds: seconds);
    await t.pump(const Duration(milliseconds: 400));
    await t.pump();
  }

  testWidgets(
    'moving without duration updates clock and defeats stale buffering',
    (t) async {
      final m = await open(t);
      media.events.add(VideoEvent(eventType: VideoEventType.bufferingStart));
      await t.pump();
      await t.pump();
      for (int i = 1; i <= 5; i++) {
        await advance(t, i);
      }
      expect(m.video!.current.inSeconds, 5);
      expect(find.text('00:05'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await t.pump(const Duration(milliseconds: 1400));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await advance(t, 6);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(m.video!.value.isCompleted, isFalse);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'exit before duration persists elapsed time without fake completion',
    (t) async {
      await open(t);
      await advance(t, 7);
      await t.pumpWidget(const SizedBox());
      expect(history['clock'], 7000);
      expect(watched['clock']['pos'], 7000);
      expect(completed(watched['clock']), isFalse);
      expect(progressOf(watched['clock']), 0);
    },
  );
  testWidgets(
    'late duration does not erase an older resume point before it is applied',
    (t) async {
      history['clock'] = 45000;
      final m = await open(t);
      await advance(t, 5);
      m.remember();
      expect(history['clock'], 45000);
      platform.updates.add(const Duration(minutes: 2));
      await t.pump();
      expect(media.positions.single.inSeconds, 45);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets('private playback without duration does not persist', (t) async {
    prefs['private'] = true;
    await open(t);
    await advance(t, 8);
    await t.pumpWidget(const SizedBox());
    expect(history, isEmpty);
    expect(watched, isEmpty);
  });
  testWidgets(
    'duration never arrives: queued seek expires with site fallback',
    (t) async {
      await open(t);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pump(const Duration(seconds: 9));
      await t.pump();
      expect(find.textContaining('无法获取时长'), findsOneWidget);
      platform.updates.add(const Duration(minutes: 2));
      await t.pump();
      expect(media.positions, isEmpty);
      await t.pump();
      expect(find.textContaining('无法获取时长'), findsNothing);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets('fullscreen denial exits fullscreen before opening site', (
    t,
  ) async {
    media.duration = const Duration(minutes: 2);
    final m = await open(t);
    await m.video!.pause();
    await t.sendKeyEvent(LogicalKeyboardKey.keyF);
    await t.pumpAndSettle();
    media.events.addError(
      PlatformException(code: 'video', message: 'HTTP 403'),
    );
    await t.pumpAndSettle();
    await t.tap(find.textContaining('点击使用站点播放器'));
    await t.pumpAndSettle();
    expect(platform.modes, [true, false]);
    expect(siteOpens, 1);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('preview receives late duration and releases subscription', (
    t,
  ) async {
    await t.pumpWidget(
      MaterialApp(
        home: ClipPreview('https://example.com/sample.webm', page: page.url),
      ),
    );
    await t.pump();
    await t.pump();
    expect(platform.updates.hasListener, isTrue);
    final v = t.widget<PlaybackView>(find.byType(PlaybackView)).controller;
    await advance(t, 2);
    expect(v.value.position.inSeconds, 2);
    platform.updates.add(const Duration(seconds: 8));
    await t.pump();
    expect(v.value.duration.inSeconds, 8);
    await t.pumpWidget(const SizedBox());
    expect(platform.updates.hasListener, isFalse);
  });
  testWidgets('chapter menu navigates relative to elapsed time before length', (
    t,
  ) async {
    page.highlights = const Highlights([], [
      (at: Duration(seconds: 5), label: 'first', hot: false, named: true),
      (at: Duration(seconds: 30), label: 'next', hot: false, named: true),
    ]);
    await open(t);
    await advance(t, 15);
    await t.tap(find.byTooltip('热点与时间跳转'));
    await t.pumpAndSettle();
    await t.tap(find.text('下一处'));
    await t.pumpAndSettle();
    platform.updates.add(const Duration(minutes: 2));
    await t.pump();
    expect(media.positions.single.inSeconds, 30);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets(
    'moving HLS keyframe samples confirm a seek despite imprecise landing',
    (t) async {
      media.duration = const Duration(minutes: 2);
      final m = await open(t);
      final v = m.video!;
      await v.seekTo(const Duration(seconds: 40));
      await advance(t, 1);
      expect(v.target.inSeconds, 40);
      expect(v.current, Duration.zero);
      await advance(t, 36);
      await advance(t, 37);
      expect(v.value.position.inSeconds, 37);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets('duration arriving at fixed position updates stored metadata', (
    t,
  ) async {
    final m = await open(t);
    await advance(t, 7);
    m.remember();
    platform.updates.add(const Duration(seconds: 70));
    await t.pump();
    m.remember();
    expect(progressOf(watched['clock']), closeTo(.1, .001));
    await t.pumpWidget(const SizedBox());
  });
  test('absolute chapters survive unknown length and relative peaks wait', () {
    const h = Highlights(
      [0, 1, 0],
      [(at: Duration(seconds: 6), label: 'first', hot: false, named: true)],
    );
    expect(h.moments(Duration.zero), h.chapters);
  });
}
