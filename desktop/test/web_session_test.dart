import 'package:veil/catalog.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:veil/prefs.dart' show prefs;

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil_desktop/web_session.dart';

class FakeBrowser extends Fake implements Webview {
  @override
  Future<List<Never>> getAllCookies() async => <Never>[];
  FakeBrowser(this.config, this.response);
  final CreateConfiguration config;
  final Map<String, dynamic> Function() response;
  final done = Completer<void>();
  String? requested;
  OnUrlRequestCallback? allowed;
  @override
  Future<void> get onClose => done.future;
  @override
  void setOnUrlRequestCallback(OnUrlRequestCallback? callback) =>
      allowed = callback;
  @override
  void launch(String url, {bool triggerOnUrlRequestEvent = true}) {
    expect(allowed!(url), isTrue);
    expect(allowed!('https://missav.ws.other.invalid/'), isFalse);
    requested = url;
    if (!config.openHidden) close();
  }

  @override
  void close() => done.complete();
  @override
  Future<String?> evaluateJavaScript(String script) async =>
      jsonEncode({'url': requested, ...response()});
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const url = 'https://missav.ws/cn';
  const html =
      '<title>Test</title><div class="thumbnail"><a href="/cn/sample-001" title="Sample"></a></div>';
  late WebSession session;
  late List<FakeBrowser> views;
  late Map<String, dynamic> response;
  setUp(() {
    views = [];
    response = {'html': html, 'agent': 'WebView2'};
    session = WebSession(
      Directory('test-profile'),
      windows: true,
      create: ({CreateConfiguration? configuration}) async {
        final view = FakeBrowser(configuration!, () => response);
        views.add(view);
        return view;
      },
    );
  });
  tearDown(() => session.dispose());

  test(
    'fresh Windows media does not start WebView2 without a profile',
    () async {
      expect(
        await session.mediaCookies(
          Uri.parse('https://video.surrit.com/main.m3u8'),
        ),
        isNull,
      );
      expect(views, isEmpty);
    },
  );
  test('existing Windows profile is reused without any visit flags', () async {
    final tmp = await Directory.systemTemp.createTemp('veil-profile-');
    addTearDown(() => tmp.delete(recursive: true));
    final dir = Directory('${tmp.path}/app');
    await dir.create();
    await Directory('${dir.path}\\WebView2').create();
    final saved = WebSession(dir, windows: true, create: session.create);
    addTearDown(saved.dispose);
    final media = Uri.parse('https://video.surrit.com/main.m3u8');
    await Future.wait([saved.mediaCookies(media), saved.mediaCookies(media)]);
    expect(views.single.config.openHidden, isTrue);
  });
  test('challenge markup prompts manual verification, not an empty list', () {
    final page = decodePage((
      url,
      '<form action="/cdn-cgi/challenge-platform/test"></form>',
    ));
    expect(page.verify, isTrue);
  });

  test('a lost profile window does not discard site routing', () async {
    await session.open(url, player: false);
    await session.load(url);
    views.first.close();
    await Future<void>.delayed(Duration.zero);
    expect(session.handles(url), isTrue);
    expect((await session.load(url)).entries.single.title, 'Sample');
    expect(views.length, 3);
  });

  test(
    'immediate manual close retains the same profile, including on search and paging',
    () async {
      expect(session.handles(url), isFalse);
      await session.open(url, player: false);
      expect(views[1].done.isCompleted, isTrue);
      expect(views.first.requested, isNull);
      expect(session.handles(url), isFalse);
      expect(views.first.done.isCompleted, isFalse);
      final pages = await Future.wait([
        session.load(url),
        session.load('$url/search/test?page=2'),
      ]);
      for (final p in pages) {
        expect(p.entries.single.title, 'Sample');
        expect(p.persist, isFalse);
        expect(p.agent, 'WebView2');
      }
      expect(views.map((v) => v.config.userDataFolderWindows).toSet(), {
        r'test-profile\WebView2',
      });
      expect(views.length, 2);
      expect(views.first.requested, endsWith("page=2"));
      session.dispose();
      expect(views.first.done.isCompleted, isTrue);
    },
  );

  test(
    'another challenge prompts for manual verification without exporting browser cookies',
    () async {
      await session.open(url, player: false);
      response = {'verify': true};
      expect((await session.load(url)).verify, isTrue);
      await session.open(url, player: false);
      response = {
        'url': 'https://missav.ai/cn',
        'html': html,
        'agent': 'WebView2',
      };
      expect((await session.load(url)).url, 'https://missav.ai/cn');
      expect(views.length, 3);
    },
  );

  test(
    'reject unrelated URLs and recover the queue after an unexpected redirect',
    () async {
      await session.open(url, player: false);
      for (final link in [
        'http://missav.ws',
        'https://missav.com.evil.test',
        'https://www.pornhub.com',
      ]) {
        expect(session.handles(link), isFalse);
      }
      response = {'url': 'https://other.invalid', 'html': html};
      await expectLater(session.load(url), throwsFormatException);
      response = {'html': html, 'agent': 'WebView2'};
      await session.open(url, player: false);
      expect((await session.load(url)).entries, isNotEmpty);
    },
  );

  test(
    'WebKit uses a single page at a time and retains only a usable site',
    () async {
      const channel = MethodChannel('veil/desktop');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final remembered = <int>[];
      final ops = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == "showSite") return null;
        ops.add(call.method);
        if (call.method == 'readPage') return jsonEncode(response);
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        prefs.clear();
      });
      session = WebSession(
        Directory('profile'),
        windows: false,
        remember: remembered.add,
        create: ({CreateConfiguration? configuration}) async =>
            FakeBrowser(configuration!, () => response),
      );
      await session.open(url, player: false);
      response = {'url': url, 'verify': true};
      expect((await session.load(url)).verify, isTrue);
      expect(remembered, isEmpty);
      expect(session.handles(url), isFalse);
      await session.open(url, player: false);
      response = {
        'url': 'https://missav.ai/cn',
        'html': html,
        'agent': 'WebKit',
      };
      final pages = await Future.wait([session.load(url), session.load(url)]);
      expect(pages.last.entries.single.title, 'Sample');
      expect(remembered, [1]);
      expect(ops, [
        for (int i = 0; i < 3; i++) ...['openPage', 'readPage', 'closePage'],
      ]);
      expect(session.handles('https://www.pornhub.com'), isFalse);
      prefs['private'] = true;
      await session.open(url, player: false);
      await session.load(url);
      expect(remembered, [1]);
      session.dispose();
    },
  );

  test('restart restores browser routing only for selected sites', () async {
    session = WebSession(
      Directory('profile'),
      windows: true,
      restored: [1, -1, 2],
      create: ({CreateConfiguration? configuration}) async {
        final view = FakeBrowser(configuration!, () => response);
        views.add(view);
        return view;
      },
    );
    expect(session.handles('https://www.pornhub.com'), isFalse);
    expect(session.handles('https://other.invalid'), isFalse);
    expect(session.handles('https://missav.ai/cn'), isTrue);
    expect((await session.load(url)).entries.single.title, 'Sample');
    expect(views.every((v) => v.config.openHidden), isTrue);
  });

  test(
    'WebKit retries a public detail after a transient script failure and clears routing',
    () async {
      const channel = MethodChannel('veil/desktop');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      int samples = 0;
      final calls = <String>[];
      const detail = 'https://missav.ws/cn/test-123';
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method != 'readPage') return null;
        if ((call.arguments as String).contains('outerHTML'))
          return jsonEncode({
            'url': detail,
            'agent': 'test',
            'html': '<video class="player" src="blob:test"></video>',
          });
        if (++samples == 1) throw PlatformException(code: 'temporary');
        return jsonEncode({
          'page': detail,
          'agent': 'test',
          'stream': 'https://surrit.com/test/master.m3u8',
        });
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      session = WebSession(
        Directory('profile'),
        windows: false,
        fetch: (u) async => Catalog(u, 'test')..video = true,
      );
      final result = await session.load(detail);
      expect(result.sources['自动'], 'https://surrit.com/test/master.m3u8');
      expect(samples, 2);
      await session.open(url, player: false);
      expect(session.handles(url), isTrue);
      await session.clear();
      expect(session.handles(url), isFalse);
      expect(calls.last, 'clearSite');
    },
  );

  test(
    'first HTTP verification checks the browser profile but leaves a real challenge to the user',
    () async {
      session = WebSession(
        Directory('profile'),
        windows: true,
        fetch: (url) async => Catalog(url, '')..verify = true,
        create: ({configuration}) async =>
            FakeBrowser(configuration!, () => response),
      );
      response = {'verify': true};
      expect((await session.load(url)).verify, isTrue);
      expect(session.handles(url), isFalse);
      response = {'html': html, 'agent': 'test'};
      expect((await session.load(url)).entries.single.title, 'Sample');
      expect(session.handles(url), isTrue);
    },
  );

  test(
    'retry uses only the player sample, without a catalog request',
    () async {
      const detail = 'https://missav.ws/cn/test-001';
      response = {
        'agent': 'test',
        'page': detail,
        'stream': 'https://surrit.com/a/master.m3u8',
      };
      final info = await session.resolve(detail);
      expect(info?['url'], response['stream']);
      expect(views.length, 1);
      response = {'page': detail, 'error': 'verify'};
      expect((await session.resolve(detail))?['error'], 'verify');
      expect(views.length, 1);
    },
  );
}
