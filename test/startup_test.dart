import 'dart:async';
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
  bool get desktop => false;
  @override
  bool get foreground => true;
  int probes = 0, canceled = 0;
  @override
  Future<Map<String, String>?> resolve(String url) async {
    probes++;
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
