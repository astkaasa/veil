// Headless integration checks with real libmpv, local files and loopback HTTP.
// FFmpeg can generate a fixture. VEIL_HLS_SAMPLE overrides it.
import 'dart:io';
import 'dart:ffi';

import 'package:flutter/services.dart';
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

bool startMpv() {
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
    return false;
  }
  MediaKit.ensureInitialized();
  NativePlayer.test = true;
  addTearDown(() => NativePlayer.test = false);
  return true;
}

Future<File?> localPlaylist() async {
  if (!startMpv()) return null;
  final supplied = Platform.environment['VEIL_HLS_SAMPLE'];
  if (supplied != null) return File(supplied).absolute;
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
      final backend = _DelayedDuration()..register();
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
      controller.watchLength(backend.durations(controller.playerId!));
      for (int i = 0; i < 40 && backend.seeks.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(controller.value.duration.inSeconds, greaterThanOrEqualTo(15));
      final requested = controller.value.duration * .5;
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

  test('paused HLS seeks in both directions with a second copy open', () async {
    final sample = await localPlaylist();
    if (sample == null) return;
    final backend = DesktopVideo.headless()..register();
    final c = PlaybackController.file(sample);
    final other = PlaybackController.file(sample);
    addTearDown(c.dispose);
    addTearDown(other.dispose);
    await c.initialize();
    await other.initialize();
    final id = c.playerId!;
    expect(id, isNot(other.playerId));
    c.watchLength(backend.durations(id));
    await c.play();
    await Future<void>.delayed(const Duration(milliseconds: 850));
    await c.pause();
    for (final n in [12, 4]) {
      final target = Duration(seconds: n);
      await c.userSeek(target);
      for (int i = 0; i < 30 && c.confirming; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      final decoder = await backend.getPosition(id);
      expect(c.confirming, isFalse);
      expect(c.playing, isFalse);
      expect((decoder - target).inMilliseconds.abs(), lessThan(1100));
      expect((c.current - decoder).inMilliseconds.abs(), lessThan(1100));
      expect((await backend.getPosition(other.playerId!)).inSeconds, 0);
    }
  });

  for (final status in [401, 403, 404, 302]) {
    test('playlist open failure with HTTP $status', () async {
      if (!startMpv()) return;
      // Both mpv and Dart must reach the same loopback server. The widget
      // binding otherwise replaces the Dart request with a synthetic 400.
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previous);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var probes = 0;
      var gets = 0;
      server.listen((r) async {
        expect(r.uri.path, '/blocked.m3u8');
        if (r.method == 'HEAD') {
          probes++;
          expect(r.headers.value('cookie'), isNull);
          expect(r.headers.value('authorization'), isNull);
          expect(r.headers.value('user-agent'), 'VeilTest');
          r.response.statusCode = status;
          if (status == 302) r.response.headers.set('location', '/other');
        } else {
          gets++;
          r.response.statusCode = status == 302 ? 404 : status;
        }
        await r.response.close();
      });
      DesktopVideo.headless().register();
      final c = PlaybackController(
        Uri.parse('http://127.0.0.1:${server.port}/blocked.m3u8'),
        httpHeaders: const {
          'User-Agent': 'VeilTest',
          'Cookie': 'test=local',
          'Authorization': 'test',
        },
      );
      addTearDown(c.dispose);
      final denied = status == 401 || status == 403;
      await expectLater(
        c.initialize(timeout: const Duration(seconds: 6)),
        throwsA(
          isA<PlatformException>().having(
            (e) => e.message,
            'category',
            denied ? equals('access_denied') : isNot('access_denied'),
          ),
        ),
      );
      expect(c.phase, PlaybackPhase.failed);
      expect(c.value.errorDescription == 'access_denied', denied);
      expect(gets, greaterThan(0));
      expect(probes, lessThanOrEqualTo(1));
    });
  }
}
