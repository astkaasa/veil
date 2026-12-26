import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:veil/media_session.dart';
import 'package:veil_desktop/desktop.dart';
import 'package:veil_desktop/web_session.dart';

void main() {
  test(
    'concurrent requests share only an in-flight cookie read for the exact URI',
    () async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previous);
      final http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => http.close(force: true));
      final source = Uri.parse('http://127.0.0.1:${http.port}/a.ts');
      final received = <String?>[];
      http.listen((r) async {
        received.add(r.headers.value('cookie'));
        await r.response.close();
      });
      int reads = 0;
      final gate = Completer<String?>();
      final session = await MediaSession.open(
        source,
        allowed: (u) => u == source,
        headers: {},
        cookies: (u) async => ++reads == 1 ? gate.future : null,
      );
      addTearDown(session.close);
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      Future<void> load() async {
        final res = await (await client.getUrl(session.local)).close();
        await res.drain<void>();
      }

      final pair = Future.wait([load(), load()]);
      while (reads == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
      gate.complete('active=1');
      await pair;
      expect(reads, 1);
      await load();
      expect(received, ['active=1', 'active=1', null]);
    },
  );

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

  test('desktop playback does not require a catalog visit', () {
    final platform = DesktopPlatform([]);
    expect(platform.mediaSession(0), isTrue);
    expect(platform.mediaSession(1), isTrue);
    expect(platform.mediaSession(-1), isFalse);
  });

  for (final mode in [
    'throw',
    'timeout',
    'empty',
    'public',
    'denied',
    'persistent',
  ]) {
    test(
      'media lookup $mode has bounded retries and preserves origin',
      () async {
        final previous = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = previous);
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final source = Uri.parse('http://127.0.0.1:${server.port}/main.m3u8');
        final sent = <String?>[];
        server.listen((r) async {
          final cookie = r.headers.value('cookie');
          sent.add(cookie);
          expect(r.headers.value('origin'), 'https://missav.ws');
          if (mode == 'public' || (cookie == 'ok=1' && mode != 'denied')) {
            r.response.write('#EXTM3U\n');
          } else {
            r.response.statusCode = 403;
          }
          await r.response.close();
        });
        var reads = 0;
        final session = await MediaSession.open(
          source,
          allowed: (uri) => uri == source,
          cookies: (uri) async {
            reads++;
            if (mode == 'empty') return null;
            if (mode == 'timeout' && reads == 1)
              await Future<void>.delayed(const Duration(milliseconds: 2200));
            if (mode == 'persistent' || (reads == 1 && mode != 'denied'))
              throw StateError('unavailable');
            return 'ok=1';
          },
          headers: const {'Origin': 'https://missav.ws'},
        );
        addTearDown(session.close);
        final client = HttpClient();
        addTearDown(() => client.close(force: true));
        final local = await client.getUrl(session.local);
        local.headers.set('Origin', 'https://untrusted.invalid');
        final blocked = await local.close();
        expect(blocked.statusCode, 404);
        await blocked.drain<void>();
        expect(reads, 0);
        final response = await (await client.getUrl(session.local)).close();
        await response.drain<void>();
        final recovered = mode == 'throw' || mode == 'timeout';
        expect(response.statusCode, recovered || mode == 'public' ? 200 : 403);
        expect(reads, recovered || mode == 'persistent' ? 2 : 1);
        expect(
          sent,
          recovered ? [null, 'ok=1'] : [mode == 'denied' ? 'ok=1' : null],
        );
        expect(
          session.anonymousDenial,
          mode == 'empty' || mode == 'persistent',
        );
      },
    );
  }
}
