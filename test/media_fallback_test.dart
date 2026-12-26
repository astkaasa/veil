import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil/platform.dart';
import 'package:veil/startup.dart';
import 'package:veil/playback_controller.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'player_test.dart' show FakeMedia;

class _Host extends AndroidPlatform {
  _Host(this.cookie);
  final String? cookie;
  @override
  bool mediaSession(int site) => true;
  @override
  Future<String?> mediaCookies(Uri url) async => cookie;
}

// Redirect Dart's upstream transport to a local fixture without changing
// the URL checked by production service and cookie policy.
class _Upstream extends Fake implements HttpClient {
  _Upstream(this.origin, this.client);
  final Uri origin;
  final HttpClient client;
  @override
  set autoUncompress(bool value) => client.autoUncompress = value;
  @override
  set connectionTimeout(Duration? value) => client.connectionTimeout = value;
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) =>
      client.openUrl(method, origin.resolve(url.path));
  @override
  void close({bool force = false}) => client.close(force: force);
}

class _Decoder extends FakeMedia {
  _Decoder(this.client);
  final HttpClient client;
  @override
  Future<int> create(DataSource source) async {
    final id = await super.create(source);
    final uri = Uri.parse(source.uri!);
    if (uri.isScheme('https')) return id;
    final res = await (await client.getUrl(uri)).close();
    await res.drain<void>();
    throw PlatformException(
      code: 'video',
      message: 'http_status_${res.statusCode}',
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final cookie in [null, 'session=fixture']) {
    test(
      'MissAV transport after HTTP 403, credentialed=${cookie != null}',
      () async {
        final previous = HttpOverrides.current;
        final before = host;
        final backend = VideoPlayerPlatform.instance;
        addTearDown(() {
          HttpOverrides.global = previous;
          host = before;
          VideoPlayerPlatform.instance = backend;
        });
        HttpOverrides.global = null;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((r) async {
          expect(r.headers.value('cookie'), cookie);
          expect(r.headers.value('origin'), 'https://missav.ws');
          r.response.statusCode = 403;
          await r.response.close();
        });
        final decoder = _Decoder(HttpClient());
        addTearDown(() => decoder.client.close(force: true));
        VideoPlayerPlatform.instance = decoder;
        host = _Host(cookie);
        startupMemory.clear();
        addTearDown(startupMemory.clear);
        if (cookie != null)
          startupMemory.route(
            startupMemory.epoch,
            'https://missav.ws|https://video.surrit.com',
            true,
          );
        final transport = _Upstream(
          Uri.parse('http://127.0.0.1:${server.port}'),
          HttpClient(),
        );
        final source = Uri.parse('https://video.surrit.com/test/main.m3u8');
        PlaybackController open(bool direct) => PlaybackController(
          source,
          direct: direct,
          learn: cookie != null,
          timing: StartupTrace().begin(),
          httpHeaders: const {
            'Origin': 'https://missav.ws',
            'Referer': 'https://missav.ws/',
          },
        );
        await HttpOverrides.runZoned(() async {
          final first = open(false);
          addTearDown(first.dispose);
          await expectLater(
            first.initialize(),
            throwsA(
              isA<PlatformException>().having(
                (e) => e.message,
                'reason',
                'http_status_403',
              ),
            ),
          );
          expect(decoder.requests.single.httpHeaders, isEmpty);
          expect(first.canRetryDirect, cookie == null);
          if (first.canRetryDirect) {
            final second = open(true);
            addTearDown(second.dispose);
            await second.initialize();
            expect(decoder.requests.last.uri, source.toString());
            expect(
              decoder.requests.last.httpHeaders.containsKey('Cookie'),
              isFalse,
            );
            expect(second.canRetryDirect, isFalse);
          }
        }, createHttpClient: (_) => transport);
      },
    );
  }
}
