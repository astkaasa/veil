import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:veil/cache.dart';
import 'package:veil/catalog.dart';
import 'package:veil/main.dart';
import 'package:veil/player.dart';
import 'package:veil/prefs.dart';
import 'package:veil/preview_links.dart';
import 'package:veil/reader.dart' show ReaderState;

import 'player_test.dart' show FakeMedia;

const a = 'https://www.pornhub.com/view_video.php?viewkey=a';
const b = 'https://www.pornhub.com/view_video.php?viewkey=b';
const fresh = 'https://ew.phncdn.com/clip.webm?validto=4102444800';
const expired = 'https://ew.phncdn.com/clip.webm?validto=123';
const low = 'https://cdn.example.org/low.m3u8';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late FakeMedia media;
  setUp(() {
    prefs.clear();
    history.clear();
    watched.clear();
    catalogs.clear();
    autoplay = false;
    columns = 2;
    VideoPlayerPlatform.instance = media = FakeMedia();
    messenger.setMockMethodCallHandler(bridge, (_) async => null);
    messenger.setMockMethodCallHandler(tracks, (_) async => null);
  });

  test(
    'PH accepts lazy media on the card, anchor, second image or video source',
    () {
      final p = decodePage((
        homes.first,
        '''
    <div class="videoBox" data-mediabook="//cdn.example.org/1.webm?x=1&amp;y=2"><a href="$a"><img></a></div>
    <div class="videoBox"><a href="$b" data-preview-url="/2.mp4"><img data-preview="true"></a></div>
    <li data-video-vkey="c"><a href="${a}c"><img data-mediabook="data:image/png,xx"><img data-mediabook="/3.webm"></a></li>
    <div class="videoblock"><a href="${a}d"><img data-preview="/placeholder.jpg"></a>
      <video src="blob:foo"><source src="http://bad.example.org/4.mp4"><source data-src="/4.webm"></video></div>
    <div class="videoBox"><a href="${a}e"><img data-preview="false"></a><div class="ads"><video src="/ad.mp4"></video></div></div>
    <div class="videoBox"><a href="${a}f"><img data-mediabook="//ew.phncdn.com/short/id?validto=4102444800"></a></div>
    ''',
      ));
      expect(p.entries.map((e) => e.clip), [
        'https://cdn.example.org/1.webm?x=1&y=2',
        '${homes.first}2.mp4',
        '${homes.first}3.webm',
        '${homes.first}4.webm',
        '',
        'https://ew.phncdn.com/short/id?validto=4102444800',
      ]);
    },
  );

  test('both PH expiry formats are recognized only on the media CDN', () {
    expect(phClipExpired(expired), isTrue);
    expect(
      phClipExpired(
        'https://kw.phncdn.com/c.webm?hdnea=st%3D1~exp%3D123~acl%3Dfoo',
      ),
      isTrue,
    );
    expect(phClipExpired(fresh), isFalse);
    expect(
      phClipExpired('https://other.example.org/1.webm?validto=1'),
      isFalse,
    );
  });

  test(
    'concurrent renewals share a page and match viewkey, never position',
    () async {
      final requests = <String>[];
      const second = 'https://www.pornhub.com/recommended?page=2';
      final links = PreviewLinks((url) async {
        requests.add(url);
        return Catalog(url, '')
          ..entries.addAll([
            const TileData(b, 'B', clip: 'https://cdn.example.org/b.webm'),
            const TileData(
              'https://cn.pornhub.com/view_video.php?ref=x&viewkey=a',
              'A',
              clip: fresh,
            ),
          ]);
      });
      final results = await Future.wait([
        for (final url in [a, b])
          links.recover(
            TileData(url, '', clip: expired),
            second,
            manual: false,
            active: () => true,
          ),
      ]);
      expect(requests, [second]);
      expect(results.first?.url, fresh);
      expect(results.last?.url, endsWith('/b.webm'));
    },
  );

  test(
    'never sample on autoplay, a verification page or a different video',
    () async {
      for (final reason in ['auto', 'verify', 'mismatch']) {
        final requests = <String>[];
        final links = PreviewLinks((url) async {
          requests.add(url);
          if (url == homes.first) {
            return Catalog(url, '')..verify = reason == 'verify';
          }
          return Catalog(b, 'Wrong')
            ..video = true
            ..sources['240p'] = low;
        });
        expect(
          await links.recover(
            const TileData(a, 'A'),
            homes.first,
            manual: reason != 'auto',
            active: () => true,
          ),
          isNull,
        );
        expect(requests, [homes.first, if (reason == 'mismatch') a]);
      }
    },
  );

  Future<void> show(
    WidgetTester t,
    Future<Catalog> Function(String) load, {
    String? url,
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 720);
    addTearDown(t.view.reset);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpWidget(
      MaterialApp(home: Reader(url ?? homes.first, loader: load)),
    );
    await t.pumpAndSettle();
  }

  testWidgets(
    'missing clip still has a working button, with no background detail load',
    (t) async {
      autoplay = true;
      final requests = <String>[];
      await show(t, (url) async {
        requests.add(url);
        if (url == a) {
          return Catalog(a, 'A')
            ..video = true
            ..sources.addAll({
              '720p': 'https://cdn.example.org/high.mp4',
              '240p': low,
            });
        }
        return Catalog(url, 'List')
          ..entries.addAll([
            const TileData(a, 'A'),
            const TileData('https://www.pornhub.com/model/name', 'Profile'),
          ]);
      });
      await t.pump(const Duration(seconds: 1));
      expect(requests, [homes.first]);
      expect(find.byTooltip('播放预览'), findsOneWidget);
      await t.tap(find.byTooltip('播放预览'));
      await t.pumpAndSettle();
      expect(media.requests.single.uri, low);
      expect(media.loops.last, isFalse);
      expect(media.volumes.last, 0);
      expect(find.byTooltip('停止预览'), findsOneWidget);
      await t.pump(const Duration(seconds: 8));
      await t.pumpAndSettle();
      expect(find.byTooltip('播放预览'), findsOneWidget);
      expect(history, isEmpty);
      expect(watched, isEmpty);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'expired autoplay refreshes just the originating page and preserves the grid',
    (t) async {
      autoplay = true;
      const second = 'https://www.pornhub.com/recommended?page=2';
      final requests = <String>[];
      await show(t, (url) async {
        requests.add(url);
        if (url == second) {
          return Catalog(url, '')
            ..entries.add(const TileData(a, 'New', clip: fresh));
        }
        return Catalog(url, 'Grid')
          ..entries.add(
            const TileData(a, 'Original', clip: expired, listUrl: second),
          );
      });
      await t.pump(const Duration(milliseconds: 400));
      await t.pumpAndSettle();
      expect(requests, [homes.first, second]);
      expect(media.requests.single.uri, fresh);
      expect(find.text('Original'), findsOneWidget);
      expect(find.text('New'), findsNothing);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'stopping a pending lookup prevents late playback and detail requests',
    (t) async {
      final pending = Completer<Catalog>();
      int count = 0;
      await show(t, (url) async {
        if (++count > 1) return pending.future;
        return Catalog(url, '')..entries.add(const TileData(a, 'A'));
      });
      await t.tap(find.byTooltip('播放预览'));
      await t.pump();
      await t.tap(find.byTooltip('停止预览'));
      await t.pump();
      pending.complete(Catalog(homes.first, ''));
      await t.pumpAndSettle();
      expect(count, 2);
      expect(media.requests, isEmpty);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'related previews require a tap, pausing the main player until the user resumes',
    (t) async {
      autoplay = true;
      await show(
        t,
        (url) async => Catalog(url, 'Title')
          ..video = true
          ..sources['240p'] = low
          ..entries.add(const TileData(b, 'Related', clip: fresh)),
        url: a,
      );
      await t.pump(const Duration(seconds: 1));
      expect(media.requests.single.uri, low);
      final movie = t
          .state<ReaderState>(find.byType(Reader))
          .movie
          .currentState!;
      expect(movie.video!.value.isPlaying, isTrue);
      await t.tap(find.byTooltip('播放预览'));
      await t.pumpAndSettle();
      expect(movie.video!.value.isPlaying, isFalse);
      expect(media.requests.last.uri, fresh);
      await movie.video!.play();
      await t.pumpAndSettle();
      expect(find.byType(ClipPreview), findsNothing);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'a failed CDN stream gets at most one retry even on repeated errors',
    (t) async {
      int loads = 0;
      await show(
        t,
        (url) async => Catalog(url, '')
          ..entries.add(
            TileData(
              a,
              'A',
              clip: ++loads == 1 ? 'https://kw.phncdn.com/old.webm' : fresh,
            ),
          ),
      );
      await t.tap(find.byTooltip('播放预览'));
      await t.pumpAndSettle();
      for (int i = 0; i < 2; i++) {
        media.events.addError(
          PlatformException(code: 'VideoError', message: 'HTTP 472'),
        );
        await t.pump();
        await t.runAsync(() => Future<void>.delayed(Duration.zero));
        await t.pumpAndSettle();
      }
      expect(loads, 2);
      expect(media.requests.last.uri, fresh);
      expect(media.disposed, 2);
      expect(find.byTooltip('播放预览'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    },
  );
}
