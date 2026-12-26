import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:veil/playback_controller.dart';
import 'package:veil/playback_seeks.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'player_test.dart' show FakeMedia;

class _Delayed extends FakeMedia {
  Completer<Duration>? read;
  Completer<void>? seek;

  @override
  Future<Duration> getPosition(int playerId) =>
      read?.future ?? super.getPosition(playerId);

  @override
  Future<void> seekTo(int playerId, Duration position) async {
    await super.seekTo(playerId, position);
    await seek?.future;
    this.position = position;
  }
}

void main() {
  test('direct fallback only accepts public MissAV CDN HLS headers', () {
    bool eligible(String url, [Map<String, String> extra = const {}]) =>
        anonymousCdnSource(
          DataSource(
            sourceType: DataSourceType.network,
            uri: url,
            httpHeaders: {
              'Origin': 'https://missav.ws',
              'Referer': 'https://missav.ws/',
              ...extra,
            },
          ),
        );
    const cdn = 'https://video.surrit.com/main.m3u8?token=abc';
    expect(eligible(cdn), isTrue);
    expect(eligible(cdn, {'Cookie': 'private'}), isFalse);
    expect(eligible(cdn, {'Referer': 'https://missav.ws/private'}), isFalse);
    expect(eligible('https://missav.ws/main.m3u8'), isFalse);
    expect(eligible('https://surrit.com.invalid/main.m3u8'), isFalse);
    expect(eligible('https://i.phncdn.com/main.m3u8'), isFalse);
  });
  const target = Duration(seconds: 35);
  late PlaybackController controller;
  late _Delayed native;

  Future<void> open({bool known = true}) async {
    VideoPlayerPlatform.instance = native = _Delayed();
    if (!known) native.duration = Duration.zero;
    controller = PlaybackController(
      Uri.parse('https://example.org/movie.m3u8'),
    );
    await controller.initialize();
  }

  testWidgets('a clock read started before a seek cannot confirm it', (
    t,
  ) async {
    await open();
    final read = native.read = Completer<Duration>();
    final stale = controller.position;
    await controller.userSeek(target);
    read.complete(target);
    expect(await stale, isNull);
    expect(controller.current, Duration.zero);
    expect(controller.seeks.phase, SeekPhase.confirming);
    native.read = null;
    expect(await controller.position, target);
    expect(controller.seeks.phase, SeekPhase.idle);
    expect(controller.playing, isFalse);
    await controller.dispose();
  });

  testWidgets('all waiters detach when the native handle is released', (
    t,
  ) async {
    await open();
    final gate = native.seek = Completer<void>();
    final first = controller.userSeek(target);
    final second = controller.userSeek(const Duration(seconds: 60));
    expect(controller.seeks.phase, SeekPhase.sending);
    await controller.dispose();
    await Future.wait([first, second]);
    gate.complete();
    await t.pump();
    expect(native.positions, [target]);
    expect(native.disposed, 1);
    expect(controller.phase, PlaybackPhase.disposed);
    expect(controller.current, Duration.zero);
  });

  testWidgets('late metadata dispatches one combined jump while paused', (
    t,
  ) async {
    await open(known: false);
    final lengths = StreamController<Duration>.broadcast();
    controller.watchLength(lengths.stream);
    controller.deferFraction(.25);
    await controller.deferStep(const Duration(seconds: 5));
    expect(controller.seeks.phase, SeekPhase.waiting);
    expect(native.positions, isEmpty);
    lengths.add(const Duration(minutes: 2));
    await t.pump();
    expect(native.positions, [target]);
    expect(controller.seeks.phase, SeekPhase.confirming);
    await t.pump(const Duration(milliseconds: 220));
    expect(controller.current, target);
    expect(controller.seeks.phase, SeekPhase.idle);
    expect(native.plays, isEmpty);
    await controller.dispose();
    await lengths.close();
  });

  testWidgets('choosing a position after EOF takes precedence over replay', (
    t,
  ) async {
    await open();
    await controller.play();
    native.events.add(VideoEvent(eventType: VideoEventType.completed));
    await t.pump();
    expect(controller.value.isCompleted, isTrue);
    await controller.userSeek(target);
    await controller.play();
    await t.pump(const Duration(milliseconds: 220));
    expect(native.positions, [target]);
    expect(controller.current, target);
    expect(controller.playing, isTrue);
    expect(controller.value.isCompleted, isFalse);
    await controller.dispose();
  });

  for (final ms in [20000, 20200, 21600, 21700, 23000]) {
    testWidgets('paused 800ms jump reconciles the actual sample $ms', (
      t,
    ) async {
      await open();
      native.position = const Duration(seconds: 20);
      await controller.position;
      await controller.userSeek(const Duration(milliseconds: 20800));
      native.position = Duration(milliseconds: ms);
      await t.pump(const Duration(milliseconds: 3300));
      expect(controller.current, native.position);
      expect(controller.target, native.position);
      expect(controller.confirming, isFalse);
      expect(controller.playing, isFalse);
      await controller.dispose();
    });
  }

  testWidgets('slow command preserves handle and serializes latest request', (
    t,
  ) async {
    await open();
    final gate = native.seek = Completer<void>();
    final first = controller.userSeek(target);
    await t.pump(const Duration(milliseconds: 3100));
    await first;
    expect(controller.seeks.phase, SeekPhase.recovering);
    expect(native.disposed, 0);
    await controller.userSeek(const Duration(seconds: 50));
    await controller.userSeek(const Duration(seconds: 60));
    await t.pump(const Duration(seconds: 30));
    expect(controller.seeks.pending, isTrue);
    expect(native.positions, [target]);
    gate.complete();
    await t.pump(const Duration(milliseconds: 500));
    expect(native.positions.map((p) => p.inSeconds), [35, 60]);
    expect(controller.current.inSeconds, 60);
    expect(controller.phase, PlaybackPhase.ready);
    await controller.dispose();
  });
}
