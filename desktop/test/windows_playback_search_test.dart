import 'dart:io';
import 'dart:convert';
import 'dart:async';
import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil/catalog.dart';
import 'package:veil/main.dart';
import 'package:veil/prefs.dart';
import 'package:veil/source_filter.dart';
import 'package:veil_desktop/web_session.dart';

class PlatformFake extends AndroidPlatform {
  @override
  bool get desktop => true;
  @override
  Future<void> save(String name, Object value) async {}
}

class PlayerWindow extends Fake implements Webview {
  final bool loading;
  final String stream;
  PlayerWindow({
    this.loading = false,
    this.stream = 'https://surrit.com/demo/master.m3u8',
  });
  final end = Completer<void>();
  @override
  Future<void> get onClose => end.future;
  @override
  final isNavigating = ValueNotifier(false);
  @override
  void close() {
    if (!end.isCompleted) end.complete();
  }

  @override
  void setOnUrlRequestCallback(OnUrlRequestCallback? cb) {}
  @override
  void launch(String url, {bool triggerOnUrlRequestEvent = true}) {}
  @override
  Future<String?> evaluateJavaScript(String script) async =>
      loading && script.contains('outerHTML')
      ? jsonEncode({
          'url': 'https://missav.ws/cn/sample-001',
          'html': '<video class="player" src="blob:test"></video>',
          'agent': 'test',
        })
      : jsonEncode({
          'agent': 'test',
          'page': 'https://missav.ws/cn/sample-001',
          'stream': stream,
        });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    host = PlatformFake();
    autoplay = false;
    prefs.clear();
    queries.clear();
  });
  testWidgets('desktop dynamic video entry', (t) async {
    final p = decodePage((
      'https://missav.ws/cn/sample-001',
      '<video class="player" src="blob:https://missav.ws/demo"></video>',
    ));
    await t.pumpWidget(
      MaterialApp(home: Reader(p.url, loader: (_) async => p)),
    );
    await t.pumpAndSettle();
    debugPrint(
      'SOURCE sources=${p.sources.length} siteButton=${find.text("使用站点播放器").evaluate().length} retry=${find.text("重试原生播放").evaluate().length}',
    );
    expect(p.video, isTrue);
    expect(find.text('重试原生播放'), findsOneWidget);
    expect(find.text('在浏览器打开'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
  test(
    'dynamic main playlist is available before the site window opens',
    () async {
      final session = WebSession(
        Directory.systemTemp,
        windows: true,
        restored: [1],
        create: ({configuration}) async => PlayerWindow(loading: true),
      );
      final page = await session.load('https://missav.ws/cn/sample-001');
      expect(page.sources['自动'], 'https://surrit.com/demo/master.m3u8');
      session.dispose();
    },
  );
  for (final (id, stream) in [
    ('other-002', 'https://surrit.com/demo/master.m3u8'),
    ('sample-001', 'https://surrit.com/demo/preview.m3u8'),
    ('sample-001', 'https://surrit.com.example.org/master.m3u8'),
  ]) {
    test('reject unrelated playlist $stream for $id', () async {
      final view = PlayerWindow(stream: stream);
      final session = WebSession(
        Directory.systemTemp,
        windows: true,
        create: ({configuration}) async =>
            configuration!.openHidden ? PlayerWindow() : view,
      );
      Timer(const Duration(milliseconds: 100), view.close);
      await session.open('https://missav.ws/cn/$id', player: true);
      expect(session.media, isNull);
      session.dispose();
    });
  }
  for (final ms in [320, 1200]) {
    test('handover after $ms ms', () async {
      final view = PlayerWindow();
      final session = WebSession(
        Directory.systemTemp,
        windows: true,
        create: ({configuration}) async =>
            configuration!.openHidden ? PlayerWindow() : view,
      );
      Timer(Duration(milliseconds: ms), view.close);
      await session.open('https://missav.ws/cn/sample-001', player: true);
      debugPrint('HANDOFF $ms stream=${session.media != null}');
      expect(session.media?['url'], 'https://surrit.com/demo/master.m3u8');
      session.dispose();
    });
  }
  for (final size in [
    const Size(360, 420),
    const Size(600, 460),
    const Size(1024, 640),
    const Size(1280, 720),
  ]) {
    testWidgets('desktop menu $size', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = size;
      addTearDown(t.view.reset);
      t.platformDispatcher.textScaleFactorTestValue = 1.35;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      queries['0'] = List.generate(10, (i) => 'Sample $i');
      await t.pumpWidget(
        Veil(
          homes.first,
          loader: (u) async =>
              Catalog(u, 'Sample')..entries.add(TileData('$u#1', 'Demo')),
        ),
      );
      await t.pumpAndSettle();
      final top = t.getRect(find.text('Pornhub'));
      await t.tap(find.byTooltip('搜索'));
      await t.pumpAndSettle();
      final tabs = find.byType(SourceFilter);
      final other = find.descendant(of: tabs, matching: find.text('MissAV'));
      debugPrint(
        'MENU $size tabs=${t.getRect(tabs)} hittable=${other.hitTestable().evaluate().length} titleBefore=$top titleAfter=${t.getRect(find.text("Pornhub").first)}',
      );
      expect(t.getRect(find.text('Pornhub').first), top);
      expect(
        find.descendant(of: find.byType(AppBar), matching: find.text('MissAV')),
        findsOneWidget,
      );
      expect(other.hitTestable(), findsOneWidget);
      await t.tap(other);
      await t.pumpAndSettle();
      expect(find.text('搜索 MissAV'), findsOneWidget);
      await t.enterText(find.byType(TextField), 'example');
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }
}
