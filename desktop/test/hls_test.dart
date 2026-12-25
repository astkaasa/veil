// Headless integration check. Real libmpv with a null output, no screen or network.
// Linux can generate its own fixture. VEIL_HLS_SAMPLE overrides it.
import 'dart:async';
import 'dart:io';
import 'dart:ffi';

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

Future<File?> localPlaylist() async {
  final supplied = Platform.environment['VEIL_HLS_SAMPLE'];
  if (supplied != null) return File(supplied).absolute;
  if (!Platform.isLinux) {
    markTestSkipped(
      'Supply VEIL_HLS_SAMPLE and libmpv to run native HLS playback',
    );
    return null;
  }
  try {
    DynamicLibrary.open('libmpv.so.2');
  } on ArgumentError {
    markTestSkipped('Native HLS playback requires libmpv2');
    return null;
  }
  final folder = await Directory.systemTemp.createTemp('veil-hls-');
  addTearDown(() => folder.delete(recursive: true));
  final playlist = File('${folder.path}/sample.m3u8');
  try {
    final generated = await Process.run('ffmpeg', [
      '-nostdin',
      '-loglevel',
      'error',
      '-f',
      'lavfi',
      '-i',
      'testsrc2=duration=24:size=160x90:rate=12',
      '-an',
      '-c:v',
      'mpeg2video',
      '-g',
      '24',
      '-hls_time',
      '2',
      '-hls_list_size',
      '0',
      '-f',
      'hls',
      playlist.path,
    ]);
    expect(generated.exitCode, 0, reason: generated.stderr.toString());
  } on ProcessException {
    markTestSkipped('Install ffmpeg or set VEIL_HLS_SAMPLE');
    return null;
  }
  return playlist;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'HLS plays before duration, resumes and seeks without a synthetic rewind',
    () async {
      final sample = await localPlaylist();
      if (sample == null) return;
      MediaKit.ensureInitialized();
      NativePlayer.test = true;
      final backend = _Headless();
      VideoPlayerPlatform.instance = backend;
      final controller = PlaybackController.file(sample);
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
      await controller.position;
      expect(controller.value.position, greaterThan(Duration.zero));
      expect(controller.value.duration, Duration.zero);
      expect(controller.value.isCompleted, isFalse);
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
  );
}
