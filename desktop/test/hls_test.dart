// Headless integration checks with real libmpv, local files and loopback HTTP.
// FFmpeg can generate a fixture. VEIL_HLS_SAMPLE overrides it.
import 'dart:io';
import 'dart:ffi';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:veil/playback_controller.dart';
import 'package:veil/media_session.dart';
import 'package:veil/platform.dart';
import 'package:veil/startup.dart';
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

// Substitute only the fixture addresses. Both opens still use real libmpv.
class _LocalCdn extends DesktopVideo {
  _LocalCdn(this.uri) : super.headless();
  final Uri uri;
  @override
  Future<int> create(DataSource source) {
    if (source.uri == _playlist.toString()) {
      return super.create(
        DataSource(
          sourceType: DataSourceType.network,
          uri: uri.toString(),
          httpHeaders: source.httpHeaders,
          formatHint: source.formatHint,
        ),
      );
    }
    expect(Uri.parse(source.uri!).host, '127.0.0.1');
    return super.create(source);
  }
}

final _playlist = Uri.parse('https://video.surrit.com/media/main.m3u8');

class _PublicHost extends AndroidPlatform {
  @override
  bool mediaSession(int site) => true;
  @override
  Future<String?> mediaCookies(Uri uri) async => null;
}

class _FixtureOverrides extends HttpOverrides {
  _FixtureOverrides(this.denied);
  final Uri denied;
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _FixtureClient(super.createHttpClient(context), denied);
}

class _FixtureClient extends Fake implements HttpClient {
  _FixtureClient(this.client, this.denied);
  final HttpClient client;
  final Uri denied;
  @override
  set autoUncompress(bool b) => client.autoUncompress = b;
  @override
  set connectionTimeout(Duration? t) => client.connectionTimeout = t;
  @override
  Future<HttpClientRequest> openUrl(String method, Uri uri) {
    expect(uri, _playlist);
    return client.openUrl(method, denied);
  }

  @override
  Future<HttpClientRequest> headUrl(Uri uri) {
    expect(uri.host, '127.0.0.1');
    return client.headUrl(uri);
  }

  @override
  void close({bool force = false}) => client.close(force: force);
}

Future<Uri> servePlaylist(File sample, List<String> requests) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  final entry = Uri.parse('http://127.0.0.1:${server.port}/main.m3u8');
  final media = <String, File>{};
  final list = (await sample.readAsLines())
      .map((line) {
        if (line.isEmpty || line.startsWith('#')) return line;
        final path = '/part${media.length}.ts';
        media[path] = File.fromUri(sample.uri.resolve(line));
        return path;
      })
      .join('\n');
  server.listen((r) async {
    final path = r.uri.path;
    requests.add(path);
    expect(r.headers.value('cookie'), isNull);
    if (path == '/blocked.m3u8') {
      r.response.statusCode = 403;
    } else if (path == '/main.m3u8') {
      r.response.headers.set('Content-Type', 'application/vnd.apple.mpegurl');
      r.response.write('$list\n');
    } else if (media.containsKey(path)) {
      r.response.headers.set('Content-Type', 'video/mp2t');
      await r.response.addStream(media[path]!.openRead());
    } else {
      r.response.statusCode = 404;
    }
    await r.response.close();
  });
  return entry;
}

// Production HLS uses HTTP. Keep file loading as an explicit A/B diagnostic
// for libmpv builds that handle local segment paths differently.
Future<PlaybackController Function()> playbackFixture(File sample) async {
  if (Platform.environment['VEIL_HLS_FILE'] == '1') {
    return () => PlaybackController.file(sample);
  }
  final requests = <String>[];
  final entry = await servePlaylist(sample, requests);
  addTearDown(() => print('HLS requests: ${requests.take(24)}'));
  return () => PlaybackController(entry);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'HLS plays before duration, resumes and seeks without a synthetic rewind',
    () async {
      final sample = await localPlaylist();
      if (sample == null) return;
      final backend = _DelayedDuration()..register();
      final open = await playbackFixture(sample);
      final controller = open();
      addTearDown(controller.dispose);
      await controller.initialize().timeout(const Duration(seconds: 10));
      await controller.play();
      Future<void> waitForPosition(int seconds) async {
        for (int i = 0; i < 80; i++) {
          final position = await backend.getPosition(backend.id);
          if (position.inSeconds >= seconds) return;
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        fail(
          'mpv did not reach $seconds seconds, position=${await backend.getPosition(backend.id)}, playing=${controller.playing}',
        );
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
    final open = await playbackFixture(sample);
    final c = open();
    final other = open();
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
      expect(
        (decoder - target).inMilliseconds.abs(),
        lessThan(1100),
        reason: 'target=$target decoder=$decoder duration=${c.value.duration}',
      );
      expect((c.current - decoder).inMilliseconds.abs(), lessThan(1100));
      expect((await backend.getPosition(other.playerId!)).inSeconds, 0);
    }
  });

  test(
    'real HLS follows a redirect and checks each segment separately',
    () async {
      final sample = await localPlaylist();
      if (sample == null) return;
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previous);
      final site = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final cdn = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => site.close(force: true));
      addTearDown(() => cdn.close(force: true));
      final origin = Uri.parse('http://127.0.0.1:${site.port}/start.m3u8');
      final playlist = Uri.parse(
        'http://127.0.0.1:${cdn.port}/media/main.m3u8',
      );
      final observed = <String>{};
      final errors = <String>[];
      bool authorized(HttpRequest r, String expected) {
        if (r.headers.value('cookie') != expected ||
            r.headers.value('authorization') != null) {
          errors.add(r.uri.path);
          r.response.statusCode = 403;
          r.response.close();
          return false;
        }
        observed.add(expected);
        return true;
      }

      final segments = <String, File>{};
      final body = (await sample.readAsLines())
          .map((line) {
            if (line.isEmpty || line.startsWith('#')) return line;
            final key = 'clip${segments.length}.ts';
            segments['/media/$key'] = File.fromUri(sample.uri.resolve(line));
            return key;
          })
          .join('\n');
      site.listen((r) async {
        if (!authorized(r, 'site=one')) return;
        r.response.statusCode = 302;
        r.response.headers.set('location', playlist.toString());
        await r.response.close();
      });
      cdn.listen((r) async {
        if (!authorized(
          r,
          r.uri.path == playlist.path ? 'cdn=two' : 'segment=three',
        ))
          return;
        if (r.uri.path == playlist.path) {
          r.response.write('$body\n');
        } else {
          final file = segments[r.uri.path];
          if (file == null) {
            r.response.statusCode = 404;
          } else {
            await r.response.addStream(file.openRead());
          }
        }
        await r.response.close();
      });
      final session = await MediaSession.open(
        origin,
        allowed: (u) =>
            u.origin == origin.origin || u.origin == playlist.origin,
        headers: const {
          'Cookie': 'must-not-pass',
          'Authorization': 'must-not-pass',
        },
        cookies: (u) async => u.port == site.port
            ? 'site=one'
            : u.path.endsWith('.ts')
            ? 'segment=three'
            : 'cdn=two',
      );
      addTearDown(session.close);
      DesktopVideo.headless().register();
      final c = PlaybackController(session.local);
      addTearDown(c.dispose);
      await c.initialize();
      await c.play();
      for (var n = 0; n < 50 && c.current.inMilliseconds < 500; n++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(c.current.inMilliseconds, greaterThanOrEqualTo(500));
      expect(observed, {'site=one', 'cdn=two', 'segment=three'});
      expect(errors, isEmpty);
    },
  );

  test('anonymous 403 falls back to real native HLS playback', () async {
    final sample = await localPlaylist();
    if (sample == null) return;
    final previous = HttpOverrides.current;
    final old = host;
    addTearDown(() {
      HttpOverrides.global = previous;
      host = old;
    });
    HttpOverrides.global = null;
    host = _PublicHost();
    final requests = <String>[];
    final entry = await servePlaylist(sample, requests);
    startupMemory.clear();
    addTearDown(startupMemory.clear);
    final trace = StartupTrace();
    _LocalCdn(entry).register();
    PlaybackController open(bool direct) => PlaybackController(
      _playlist,
      direct: direct,
      learn: !direct,
      timing: trace.begin(),
      httpHeaders: const {
        'Origin': 'https://missav.ws',
        'Referer': 'https://missav.ws/',
      },
    );
    final first = open(false);
    addTearDown(first.dispose);
    await HttpOverrides.runWithHttpOverrides(
      () => expectLater(first.initialize(), throwsA(isA<PlatformException>())),
      _FixtureOverrides(entry.resolve('/blocked.m3u8')),
    );
    expect(first.canRetryDirect, isTrue);
    final retry = open(true);
    addTearDown(retry.dispose);
    await retry.initialize();
    await retry.play();
    for (int i = 0; i < 60 && retry.current.inMilliseconds < 500; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(retry.current.inMilliseconds, greaterThanOrEqualTo(500));
    expect(requests, containsAll(['/blocked.m3u8', '/main.m3u8', '/part0.ts']));
    expect(retry.canRetryDirect, isFalse);
    expect(trace.attempts.first.status, 403);
    expect(trace.attempts.last.advance, isNotNull);
    final before = requests.length;
    final repeat = open(false);
    addTearDown(repeat.dispose);
    await repeat.initialize();
    expect(repeat.usedPreferred, isTrue);
    expect(requests.skip(before), isNot(contains('/blocked.m3u8')));
    expect(trace.report(), isNot(contains('surrit')));
    print('HLS STARTUP ${trace.report()}');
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
