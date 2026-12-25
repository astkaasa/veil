import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:veil/media_session.dart';
import 'package:veil_desktop/web_session.dart';

void main() {
  test('media cookies stay in the service that opened the player', () {
    expect(
      mediaDestination(0, Uri.parse('https://a.phncdn.com/main.m3u8')),
      isTrue,
    );
    expect(
      mediaDestination(1, Uri.parse('https://video.surrit.com/a.ts')),
      isTrue,
    );
    for (final link in [
      'https://video.surrit.com.invalid/a.ts',
      'https://bad-surrit.com/',
      'https://user@surrit.com/',
      'https://surrit.com:9000/',
      'https://www.pornhub.com/',
      'http://surrit.com/',
      'http://127.0.0.1/',
    ]) {
      expect(mediaDestination(1, Uri.parse(link)), isFalse, reason: link);
    }
  });

  test('domain and host cookies respect path boundaries', () {
    final uri = Uri.parse('https://cdn.surrit.com/movie/clip.ts?x=1');
    expect(matchesCookie(uri, '.surrit.com', '/movie'), isTrue);
    expect(matchesCookie(uri, 'cdn.surrit.com', '/movie/'), isTrue);
    expect(matchesCookie(uri, 'surrit.com', '/'), isFalse);
    expect(matchesCookie(uri, '.surrit.com', '/mov'), isFalse);
    expect(
      matchesCookie(uri.replace(scheme: 'http'), '.surrit.com', '/'),
      isFalse,
    );
  });

  test(
    'nested playlist, attributes, Range, session clearing and close',
    () async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previous);
      final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => origin.close(force: true));
      final source = Uri.parse(
        'http://127.0.0.1:${origin.port}/main.m3u8?sign=private',
      );
      final requests = <(String, String?, String?)>[];
      origin.listen((r) async {
        final out = r.response;
        requests.add((
          r.uri.path,
          r.headers.value('cookie'),
          r.headers.value('range'),
        ));
        switch (r.uri.path) {
          case '/main.m3u8':
            out.write('#EXTM3U\n#EXT-X-MAP:URI="init.mp4"\nchild/next.m3u8\n');
          case '/child/next.m3u8':
            out.write('#EXTM3U\nclip.ts?key=private\n');
          case '/child/clip.ts':
            out.statusCode = 206;
            out.headers.set('Content-Range', 'bytes 1-2/4');
            out.contentLength = 2;
            out.write('bc');
          default:
            out.write('init');
        }
        await out.close();
      });
      String? cookie = 'active=1';
      final session = await MediaSession.open(
        source,
        allowed: (u) => u.origin == source.origin,
        cookies: (u) async => cookie,
        headers: const {},
      );
      addTearDown(session.close);
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      Future<String> get(Uri uri) async {
        final res = await (await client.getUrl(uri)).close();
        expect(res.statusCode, 200);
        return utf8.decoder.bind(res).join();
      }

      final root = await get(session.local);
      expect(root, isNot(contains('private')));
      final init = Uri.parse(root.split('"')[1]);
      expect(init.origin, session.local.origin);
      expect(await get(init), 'init');
      final child = await get(Uri.parse(root.trim().split('\n').last));
      expect(child, isNot(contains('private')));
      cookie = null;
      final req = await client.getUrl(Uri.parse(child.trim().split('\n').last));
      req.headers.set('range', 'bytes=1-2');
      req.headers.set('cookie', 'local=ignored');
      final response = await req.close();
      expect(response.statusCode, 206);
      expect(response.headers.value('content-range'), 'bytes 1-2/4');
      expect(await utf8.decoder.bind(response).join(), 'bc');
      expect(requests, [
        ('/main.m3u8', 'active=1', null),
        ('/init.mp4', 'active=1', null),
        ('/child/next.m3u8', 'active=1', null),
        ('/child/clip.ts', null, 'bytes=1-2'),
      ]);
      final unknown = await (await client.getUrl(
        session.local.resolve('/other'),
      )).close();
      expect(unknown.statusCode, 404);
      await unknown.drain<void>();
      session.close();
      await expectLater(get(session.local), throwsA(isA<IOException>()));
    },
  );
}
