import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:veil/catalog.dart';
import 'package:veil/cache.dart';
import 'package:veil/prefs.dart';
import 'package:veil/reader.dart';
import 'package:veil/startup.dart';
import 'package:veil/session.dart' show history;
import 'player_test.dart' show FakeMedia, LateDurationHost;

class _Mobile extends LateDurationHost {
  @override
  Future<bool> seekWithoutLength(int playerId, Duration to) async => false;
  bool desktopMode = false;
  @override
  bool get desktop => desktopMode;
  @override
  bool get foreground => true;
  Completer<void>? gate;
  bool sessions = false;
  @override
  bool mediaSession(int site) => sessions;
  @override
  Future<String?> mediaCookies(Uri url) async => null;
  int probes = 0, canceled = 0;
  @override
  Future<Map<String, String>?> resolve(String url) async {
    probes++;
    if (gate != null) await gate!.future;
    return {'url': source, 'agent': 'fixture'};
  }

  @override
  void cancel(String url) {
    canceled++;
  }

  @override
  Future<List<int>> heights(int playerId) async => [];
}

const address = 'https://missav.ws/cn/sample-265';
const source = 'https://video.surrit.com/movie/master.m3u8?token=secret';

class _SlowPlay extends FakeMedia {
  final command = Completer<void>();
  @override
  Future<void> play(int id) async {
    await super.play(id);
    if (id == 1) await command.future;
  }
}

class _Expired extends FakeMedia {
  @override
  Future<int> create(DataSource dataSource) async {
    if (dataSource.uri!.contains('expired')) throw StateError('expired');
    return super.create(dataSource);
  }
}

void main() {
  test('source and route expire independently without persisting', () {
    var ms = 0;
    final memory = StartupMemory(now: () => ms);
    memory.remember(memory.epoch, address, source, null);
    memory.route(memory.epoch, 'origin', true);
    expect(memory.contains(address), isTrue);
    expect(memory.contains('$address-other'), isFalse);
    ms = 60000;
    expect(memory.contains(address), isFalse);
    expect(memory.prefer('origin'), isTrue);
    ms = 180000;
    expect(memory.prefer('origin'), isFalse);
  });
  late _Mobile mobile;
  late FakeMedia media;
  setUp(() {
    final previous = host;
    final backend = VideoPlayerPlatform.instance;
    host = mobile = _Mobile();
    VideoPlayerPlatform.instance = media = FakeMedia();
    addTearDown(() async {
      prefs.clear();
      history.clear();
      watched.clear();
      catalogs.clear();
      host = previous;
      VideoPlayerPlatform.instance = backend;
      await mobile.updates.close();
    });
  });

  const route = 'https://missav.ws|https://video.surrit.com';
  const expired = 'https://video.surrit.com/expired.m3u8';
  void deny() => media.events.addError(
    PlatformException(code: 'video', message: 'access_denied'),
  );
  int reads = 0;
  Future<ReaderState> open(WidgetTester t) async {
    reads = 0;
    media.position = Duration.zero;
    await t.pumpWidget(
      MaterialApp(
        home: Reader(
          address,
          loader: (_) async {
            reads++;
            return Catalog(address, 'Demo')..video = true;
          },
        ),
      ),
    );
    await t.pump();
    await t.pump();
    return t.state<ReaderState>(find.byType(Reader));
  }

  testWidgets('clearing during the probe rejects its late source', (t) async {
    mobile.gate = Completer<void>();
    final reader = await open(t);
    expect(mobile.probes, 1);
    catalogs.clear();
    mobile.gate!.complete();
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(reader.resolving, isFalse);
    expect(media.requests, isEmpty);
    expect(startupMemory.contains(address), isFalse);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
    'clearing during detail discards even a pre-resolved desktop source',
    (t) async {
      mobile.desktopMode = true;
      final gate = Completer<Catalog>();
      await t.pumpWidget(
        MaterialApp(home: Reader(address, loader: (_) => gate.future)),
      );
      await t.pump();
      catalogs.resetMemory();
      gate.complete(
        Catalog(address, 'Old')
          ..video = true
          ..sources['自动'] = source,
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      expect(media.requests, isEmpty);
      expect(startupMemory.contains(address), isFalse);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets('clearing before progress forbids even the late route hint', (
    t,
  ) async {
    mobile.sessions = true;
    startupMemory.route(startupMemory.epoch, route, true);
    final reader = await open(t);
    expect(reader.movie.currentState!.video!.usedPreferred, isTrue);
    catalogs.clear();
    media.position = const Duration(seconds: 1);
    await t.pump(const Duration(milliseconds: 400));
    expect(startupMemory.prefer(route), isFalse);
    expect(startupMemory.contains(address), isFalse);
    await t.pumpWidget(const SizedBox());
  });

  for (final paused in [false, true]) {
    testWidgets(
      'a different video on a learned CDN gets one session fallback before progress, paused=$paused',
      (t) async {
        mobile.sessions = true;
        startupMemory.route(startupMemory.epoch, route, true);
        final reader = await open(t);
        final movie = reader.movie.currentState!;
        expect(reader.startup.hit, isFalse);
        expect(movie.video!.usedPreferred, isTrue);
        expect(movie.ready, isTrue);
        if (paused) await movie.video!.pause();
        deny();
        await t.pump();
        // Binding the real loopback listener requires an actual IO turn.
        for (int i = 0; i < 30 && media.requests.length == 1; i++) {
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await t.pump();
        }
        expect(media.requests.length, 2);
        expect(Uri.parse(media.requests.last.uri!).host, '127.0.0.1');
        expect(media.requests.last.httpHeaders, isEmpty);
        expect(movie.video!.playing, !paused);
        expect(startupMemory.prefer(route), isFalse);
        expect(reader.startup.attempts.first.failed, isNotNull);
        expect(reader.startup.attempts.last.path, '会话代理');
        deny();
        await t.pump(const Duration(seconds: 1));
        expect(media.requests.length, 2);
        expect(reads, 1);
        expect(movie.accessDenied, isTrue);
        await t.pumpWidget(const SizedBox());
      },
    );
  }

  for (final progressed in [true, false]) {
    testWidgets(
      'cached source retry is bounded by the first actual progress, progressed=$progressed',
      (t) async {
        startupMemory.remember(startupMemory.epoch, address, expired, null);
        final reader = await open(t);
        final trace = reader.startup;
        final movie = reader.movie.currentState!;
        expect(movie.ready, isTrue);
        if (progressed) media.position = const Duration(seconds: 1);
        await t.pump(const Duration(milliseconds: 400));
        deny();
        await t.pump();
        await t.pump();
        expect(reads, progressed ? 1 : 2);
        expect(media.requests.map((r) => r.uri), [
          expired,
          if (!progressed) source,
        ]);
        expect(reader.startup, same(trace));
        if (!progressed) {
          expect(trace.attempts.first.failed, isNotNull);
          expect(trace.attempts.length, 2);
          deny();
          await t.pump(const Duration(seconds: 1));
          expect(reads, 2);
          expect(media.requests.length, 2);
        }
        await t.pumpWidget(const SizedBox());
      },
    );
  }

  // At 6s the cached source fails. The original 8s gesture deadline can
  // expire on either the retired player or its replacement.
  for (final refreshAt in [7, 9]) {
    for (final lateDuration in [false, true]) {
      for (final fraction in [false, true]) {
        testWidgets(
          'refresh at ${refreshAt}s, lateDuration=$lateDuration, fraction=$fraction',
          (t) async {
            startupMemory.remember(startupMemory.epoch, address, expired, null);
            media.duration = Duration.zero;
            final key = videoKey(address);
            history[key] = 45000;
            final reader = await open(t);
            final movie = reader.movie.currentState!;
            final old = movie.video!;
            if (fraction) {
              old.deferFraction(.5);
            } else {
              await old.userSeek(const Duration(seconds: 60));
            }
            expect(old.seeks.pending, isTrue);
            await t.pump(const Duration(seconds: 6));
            mobile.gate = Completer<void>();
            deny();
            await t.pump();
            expect(mobile.probes, 1);
            await t.pump(Duration(seconds: refreshAt - 6));
            const duration = Duration(seconds: 120);
            if (!lateDuration) media.duration = duration;
            mobile.gate!.complete();
            await t.pump();
            await t.pump();
            expect(movie.video, isNot(same(old)));
            expect(media.requests.length, 2);
            if (lateDuration) {
              await t.pump(const Duration(seconds: 3));
              expect(media.positions, isEmpty);
              expect(movie.video!.seeks.pending, isFalse);
              mobile.updates.add(duration);
              await t.pump();
            }
            final target = Duration(
              seconds: refreshAt < 8 && !lateDuration ? 60 : 45,
            );
            expect(media.positions, [target]);
            expect(history[key], 45000);
            media.position = target;
            await t.pump(const Duration(milliseconds: 400));
            mobile.updates.add(duration + const Duration(seconds: 1));
            await t.pump();
            await movie.video!.prepare();
            expect(media.positions, [target]);
            await t.pumpWidget(const SizedBox());
            expect(history[key], target.inMilliseconds);
          },
        );
      }
    }
  }

  testWidgets('switching sources keeps the unconfirmed manual target', (
    t,
  ) async {
    startupMemory.remember(startupMemory.epoch, address, expired, null);
    final reader = await open(t);
    final movie = reader.movie.currentState!;
    const target = Duration(seconds: 37);
    await movie.video!.userSeek(target);
    expect(movie.video!.confirming, isTrue);
    deny();
    await t.pump();
    await t.pump();
    expect(media.positions, [target, target]);
    expect(media.requests.length, 2);
    expect(movie.video!.playing, isTrue);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a refresh spanning a cache clear cannot start another player', (
    t,
  ) async {
    startupMemory.remember(startupMemory.epoch, address, expired, null);
    final reader = await open(t);
    mobile.gate = Completer<void>();
    deny();
    await t.pump();
    expect(mobile.probes, 1);
    catalogs.clear();
    mobile.gate!.complete();
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(media.requests.length, 1);
    expect(reader.movie.currentState!.failed, isTrue);
    expect(startupMemory.contains(address), isFalse);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('desktop retries using the new document without a mobile probe', (
    t,
  ) async {
    mobile.desktopMode = true;
    startupMemory.remember(startupMemory.epoch, address, expired, null);
    var loads = 0;
    await t.pumpWidget(
      MaterialApp(
        home: Reader(
          address,
          loader: (_) async {
            final p = Catalog(address, 'Desktop')..video = true;
            if (++loads == 2) p.sources['自动'] = source;
            return p;
          },
        ),
      ),
    );
    await t.pump();
    await t.pump();
    deny();
    await t.pump();
    await t.pump(const Duration(milliseconds: 450));
    expect(mobile.probes, 0);
    expect(media.requests.map((r) => r.uri), [expired, source]);
    expect(startupMemory.contains(address), isTrue);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a locked app never reopens a failing cached video', (t) async {
    startupMemory.remember(startupMemory.epoch, address, expired, null);
    await open(t);
    appLocked = true;
    addTearDown(() => appLocked = false);
    deny();
    await t.pump();
    expect(reads, 1);
    expect(media.requests.length, 1);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('pause during a pending play command survives an async denial', (
    t,
  ) async {
    final slow = _SlowPlay();
    VideoPlayerPlatform.instance = media = slow;
    startupMemory.remember(startupMemory.epoch, address, expired, null);
    final reader = await open(t);
    final movie = reader.movie.currentState!;
    expect(media.plays, [1]);
    await movie.video!.pause();
    deny();
    await t.pump();
    slow.command.complete();
    await t.pump();
    expect(media.requests.length, 2);
    expect(media.plays, [1]);
    expect(movie.video!.playing, isFalse);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
    'automatic refresh respects pause and keeps the fullscreen player',
    (t) async {
      startupMemory.remember(startupMemory.epoch, address, expired, null);
      final reader = await open(t);
      final movie = reader.movie.currentState!;
      await t.pumpAndSettle();
      expect(movie.ready, isTrue);
      await movie.video!.pause();
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => null,
      );
      unawaited(movie.fullscreen());
      await t.pumpAndSettle();
      expect(movie.fullRoute, isNotNull);
      deny();
      await t.pumpAndSettle();
      expect(media.requests.length, 2);
      expect(movie.fullRoute?.isCurrent, isTrue);
      expect(movie.video!.playing, isFalse);
      expect(media.plays, [1]);
      Navigator.of(movie.context).pop();
      await t.pumpAndSettle();
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'expired source is discarded and resolved once even on instant refresh',
    (t) async {
      VideoPlayerPlatform.instance = media = _Expired();
      startupMemory.remember(
        startupMemory.epoch,
        address,
        'https://video.surrit.com/expired.m3u8',
        null,
      );
      var reads = 0;
      await t.pumpWidget(
        MaterialApp(
          home: Reader(
            address,
            loader: (_) async {
              reads++;
              return Catalog(address, 'test')..video = true;
            },
          ),
        ),
      );
      for (int i = 0; i < 10; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(reads, 2);
      expect(mobile.probes, 1);
      expect(media.requests.single.uri, source);
      final trace = t.state<ReaderState>(find.byType(Reader)).startup;
      expect(trace.attempts.length, 2);
      expect(trace.attempts.first.failed, isNotNull);
      expect(trace.attempts.last.advance, isNotNull);
      expect(trace.report(), contains('内存命中'));
      expect(trace.report(), contains('重新获取'));
      expect(trace.report(), isNot(contains('secret')));
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'probe overlaps detail, successful playback warms next visit and report excludes URLs',
    (t) async {
      final detail = Completer<Catalog>();
      await t.pumpWidget(
        MaterialApp(home: Reader(address, loader: (_) => detail.future)),
      );
      await t.pump();
      expect(mobile.probes, 1);
      expect(media.requests, isEmpty);
      detail.complete(Catalog(address, 'Example')..video = true);
      await t.pump();
      await t.pump();
      await t.pump(const Duration(milliseconds: 450));
      expect(media.requests.single.uri, source);
      expect(startupMemory.contains(address), isTrue);
      await t.tap(find.byTooltip('播放耗时'));
      await t.pump();
      final trace = t.state<ReaderState>(find.byType(Reader)).startup;
      expect(trace.report(), contains('动态解析'));
      expect(trace.report(), isNot(contains('secret')));
      expect(trace.attempts.single.advance, isNotNull);
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(
        MaterialApp(
          home: Reader(
            address,
            loader: (_) async => Catalog(address, 'Example')..video = true,
          ),
        ),
      );
      await t.pump();
      await t.pump();
      expect(mobile.probes, 1);
      expect(media.requests.length, 2);
      expect(t.state<ReaderState>(find.byType(Reader)).startup.hit, isTrue);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets('verification always wins over a speculative result', (t) async {
    await t.pumpWidget(
      MaterialApp(
        home: Reader(
          address,
          loader: (_) async => Catalog(address, 'Verify')..verify = true,
        ),
      ),
    );
    await t.pump();
    expect(mobile.probes, 1);
    expect(mobile.canceled, 1);
    expect(media.requests, isEmpty);
    await t.pumpWidget(const SizedBox());
  });
  test(
    'clearing session invalidates in-flight writers and private mode never warms',
    () {
      final stamp = startupMemory.epoch;
      startupMemory.remember(stamp, address, source, null);
      startupMemory.route(stamp, 'route', true);
      expect(startupMemory.contains(address), isTrue);
      catalogs.clear();
      startupMemory.remember(stamp, address, source, null);
      expect(startupMemory.contains(address), isFalse);
      expect(startupMemory.prefer('route'), isFalse);
      prefs['private'] = true;
      startupMemory.remember(startupMemory.epoch, address, source, null);
      prefs.clear();
      history.clear();
      watched.clear();
      expect(startupMemory.contains(address), isFalse);
    },
  );
}
