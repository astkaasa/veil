import 'dart:async';
import 'dart:convert';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil_desktop/windows_session.dart';

class FakeBrowser extends Fake implements Webview {
  FakeBrowser(this.config, this.response);
  final CreateConfiguration config;
  final Map<String, dynamic> response;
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
      jsonEncode({'url': requested, ...response});
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const url = 'https://missav.ws/cn';
  const html =
      '<title>Test</title><div class="thumbnail"><a href="/cn/sample-001" title="Sample"></a></div>';
  late WindowsSession session;
  late List<FakeBrowser> views;
  late Map<String, dynamic> response;
  setUp(() {
    views = [];
    response = {'html': html, 'agent': 'WebView2'};
    session = WindowsSession(
      'test-profile',
      create: ({CreateConfiguration? configuration}) async {
        final view = FakeBrowser(configuration!, response);
        views.add(view);
        return view;
      },
    );
  });
  tearDown(() => session.dispose());

  test(
    'immediate manual close retains the same profile, including on search and paging',
    () async {
      expect(session.handles(url), isFalse);
      await session.verify(url);
      expect(views[1].done.isCompleted, isTrue);
      expect(views.first.requested, isNull);
      expect(views.first.done.isCompleted, isFalse);
      final pages = await Future.wait([
        session.read(url),
        session.read('$url/search/test?page=2'),
      ]);
      for (final p in pages) {
        expect(p.entries.single.title, 'Sample');
        expect(p.persist, isFalse);
        expect(p.agent, 'WebView2');
      }
      expect(views.map((v) => v.config.userDataFolderWindows).toSet(), {
        'test-profile',
      });
      expect(views.skip(2).every((v) => v.done.isCompleted), isTrue);
      session.dispose();
      expect(views.first.done.isCompleted, isTrue);
    },
  );

  test(
    'another challenge prompts for manual verification without exporting browser cookies',
    () async {
      await session.verify(url);
      response = {'verify': true};
      expect((await session.read(url)).verify, isTrue);
      await session.verify(url);
      response = {
        'url': 'https://missav.ai/cn',
        'html': html,
        'agent': 'WebView2',
      };
      expect((await session.read(url)).url, 'https://missav.ai/cn');
      expect(views.length, 5);
    },
  );

  test(
    'reject unrelated URLs and recover the queue after an unexpected redirect',
    () async {
      await session.verify(url);
      for (final link in [
        'http://missav.ws',
        'https://missav.com.evil.test',
        'https://www.pornhub.com',
      ]) {
        expect(session.handles(link), isFalse);
        expect(() => session.read(link), throwsArgumentError);
      }
      response = {'url': 'https://other.invalid', 'html': html};
      await expectLater(session.read(url), throwsFormatException);
      response = {'html': html, 'agent': 'WebView2'};
      expect((await session.read(url)).entries, isNotEmpty);
    },
  );
}
