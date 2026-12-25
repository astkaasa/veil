// Headless integration check. Real libmpv with a null output, no screen or network.
// FFmpeg can generate a fixture. VEIL_HLS_SAMPLE overrides it.
import 'dart:async';
import 'dart:io';
import 'dart:ffi';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:veil/playback_controller.dart';
import 'package:veil_desktop/video.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

// Keep DesktopVideo creation, events, protocol rules, controls and disposal.
// Only omit the Flutter texture and delay the initial duration.
class _DelayedDuration extends DesktopVideo {
  _DelayedDuration() : super.headless();
  final seeks = <Duration>[];
  late int id;
  @override
  Future<int> create(DataSource source) async =>
      id = await super.create(source);

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => super
      .videoEventsFor(playerId)
      .map(
        (event) => event.eventType == VideoEventType.initialized
            ? VideoEvent(
                eventType: event.eventType,
                size: event.size,
                duration: Duration.zero,
              )
            : event,
      );

  @override
  Future<void> seekTo(int playerId, Duration position) {
    seeks.add(position);
    return super.seekTo(playerId, position);
  }
}

void unavailable(String reason) {
  if (Platform.environment['VEIL_REQUIRE_HLS'] == '1') fail(reason);
  markTestSkipped(reason);
}

Future<File?> localPlaylist() async {
  final supplied = Platform.environment['VEIL_HLS_SAMPLE'];
  if (supplied != null) return File(supplied).absolute;
  final libraries = [
    if (Platform.environment['LIBMPV_LIBRARY_PATH'] case final String path)
      path,
    if (Platform.isLinux) ...['libmpv.so.2', 'libmpv.so'],
    if (Platform.isWindows) ...['libmpv-2.dll', 'mpv-2.dll'],
    if (Platform.isMacOS) 'Mpv.framework/Mpv',
  ];
  if (!libraries.any((name) {
    try {
      DynamicLibrary.open(name);
      return true;
    } on ArgumentError {
      return false;
    }
  })) {
    unavailable('Provide libmpv or set LIBMPV_LIBRARY_PATH');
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
    if (generated.exitCode != 0) {
      unavailable('Unable to encode HLS sample: ${generated.stderr}');
      return null;
    }
  } on ProcessException {
    unavailable('Install ffmpeg or set VEIL_HLS_SAMPLE');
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
      final backend = _DelayedDuration()..register();
      addTearDown(() => NativePlayer.test = false);
      final controller = PlaybackController.file(sample);
      addTearDown(controller.dispose);
      await controller.initialize().timeout(const Duration(seconds: 10));
      await controller.play();
      Future<void> waitForPosition(int seconds) async {
        for (int i = 0; i < 80; i++) {
          final position = await backend.getPosition(backend.id);
          if (position.inSeconds >= seconds) return;
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        fail('mpv did not reach $seconds seconds');
      }

      await waitForPosition(1);
      await controller.position;
      expect(controller.value.position, greaterThan(Duration.zero));
      expect(controller.value.duration, Duration.zero);
      expect(controller.value.isCompleted, isFalse);
      await controller.pause();
      controller.deferFraction(0.5);
      await controller.play();
      await waitForPosition(2);
      expect(backend.seeks, isEmpty);
      final late = Completer<Duration>();
      controller.watchLength(
        backend.durations(controller.dataSource),
        onLength: (target) {
          if (target != null && !late.isCompleted) late.complete(target);
        },
      );
      final requested = await late.future.timeout(const Duration(seconds: 4));
      expect(controller.value.duration.inSeconds, greaterThanOrEqualTo(15));
      expect(requested, controller.value.duration * .5);
      await controller.userSeek(requested);
      await waitForPosition(requested.inSeconds);
      expect(backend.seeks, [requested]);
      await controller.userSeek(Duration.zero);
      expect(backend.seeks.last, Duration.zero);
      for (int i = 0; i < 30; i++) {
        if ((await backend.getPosition(backend.id)).inSeconds < 2) break;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect((await backend.getPosition(backend.id)).inSeconds, lessThan(2));
    },
  );
}
