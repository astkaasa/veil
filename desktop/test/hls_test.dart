// Opt-in integration check. Real libmpv with a null output, no screen or network.
// Supply a local HLS VOD longer than 15s in VEIL_HLS_SAMPLE.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:veil/playback_controller.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

// Hold back duration deterministically while letting mpv handle every transport
// command. No Flutter texture registration is required in a headless test.
class _Headless extends VideoPlayerPlatform {
  final player = Player();
  final seeks = <Duration>[];

  @override
  Future<void> init() async {}
  @override
  Future<int> create(DataSource dataSource) async {
    await player.open(Media(dataSource.uri!), play: false);
    return 1;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) async* {
    if ((player.state.videoParams.dw ?? 0) == 0) {
      await player.stream.videoParams
          .firstWhere((p) => (p.dw ?? 0) > 0)
          .timeout(const Duration(seconds: 8));
    }
    yield VideoEvent(
      eventType: VideoEventType.initialized,
      duration: Duration.zero,
    );
  }

  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {}
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<void> play(int playerId) => player.play();
  @override
  Future<void> pause(int playerId) => player.pause();
  @override
  Future<Duration> getPosition(int playerId) async => player.state.position;
  @override
  Future<void> seekTo(int playerId, Duration position) {
    seeks.add(position);
    return player.seek(position);
  }

  @override
  Future<void> dispose(int playerId) => player.dispose();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final sample = Platform.environment['VEIL_HLS_SAMPLE'];
  test(
    'HLS plays before duration, resumes and seeks without a synthetic rewind',
    () async {
      MediaKit.ensureInitialized();
      NativePlayer.test = true;
      final backend = _Headless();
      VideoPlayerPlatform.instance = backend;
      final controller = PlaybackController(File(sample!).absolute.uri);
      addTearDown(controller.dispose);
      await controller.initialize().timeout(const Duration(seconds: 10));
      await controller.play();
      final player = backend.player;
      Future<void> waitForPosition(int seconds) async {
        if (player.state.position.inSeconds >= seconds) return;
        await player.stream.position
            .firstWhere((v) => v.inSeconds >= seconds)
            .timeout(const Duration(seconds: 8));
      }

      await waitForPosition(1);
      await controller.pause();
      controller.deferStep(const Duration(seconds: 10));
      await controller.play();
      await waitForPosition(2);
      expect(backend.seeks, isEmpty);
      expect(player.state.duration.inSeconds, greaterThan(15));
      final requested = controller.acceptDuration(player.state.duration)!;
      expect(requested.inSeconds, inInclusiveRange(10, 14));
      await controller.userSeek(requested);
      await waitForPosition(requested.inSeconds);
      expect(backend.seeks, [requested]);
      await controller.userSeek(Duration.zero);
      expect(backend.seeks.last, Duration.zero);
    },
    skip: sample == null,
  );
}
