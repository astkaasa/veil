import 'dart:async';
import 'dart:convert';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:flutter/foundation.dart';
import 'package:veil/catalog.dart';

/// Keep a blank controller alive while the visible sign-in window closes.
/// WebView2 owns all cookies, including session-only and path-scoped cookies.
class WindowsSession {
  WindowsSession(this.folder, {this.create = WebviewWindow.create});
  final String folder;
  final Future<Webview> Function({CreateConfiguration? configuration}) create;
  Webview? _anchor;
  Webview? _page;
  bool _disposed = false;
  Future<void> _queue = Future.value();

  Future<Webview> _newView() async {
    final view = await create(
      configuration: CreateConfiguration(
        openHidden: true,
        titleBarHeight: 0,
        userDataFolderWindows: folder,
        denyCameraAndMicrophone: true,
      ),
    );
    if (_disposed) {
      view.close();
      throw StateError('Session closed');
    }
    return view;
  }

  Future<void> prepare() async {
    if (_anchor != null) return;
    final view = await _newView();
    _anchor = view;
    unawaited(
      view.onClose.then((_) {
        if (_anchor == view) _anchor = null;
      }),
    );
  }

  Future<void> verify(String url) async {
    if (siteOf(Uri.parse(url)) != 1) throw ArgumentError.value(url, 'url');
    await prepare();
    final window = await create(
      configuration: CreateConfiguration(
        title: 'Veil · 请手动验证，看到站点内容后关闭本窗口，主窗口将自动刷新',
        titleBarHeight: 0,
        userDataFolderWindows: folder,
        denyCameraAndMicrophone: true,
        windowWidth: 960,
        windowHeight: 720,
      ),
    );
    window.setOnUrlRequestCallback(
      (s) => siteOf(Uri.tryParse(s) ?? Uri()) == 1,
    );
    window.launch(url);
    await window.onClose;
  }

  bool handles(String url) =>
      !_disposed && _anchor != null && siteOf(Uri.tryParse(url) ?? Uri()) == 1;

  Future<Catalog> read(String url) {
    if (!handles(url)) throw ArgumentError.value(url, 'url');
    final request = _queue.then((_) => _read(url));
    _queue = request.then<void>((_) {}, onError: (Object _) {});
    return request;
  }

  Future<Catalog> _read(String url) async {
    if (!handles(url)) throw StateError('Session closed');
    final view = await _newView();
    _page = view;
    var closed = false;
    unawaited(view.onClose.then((_) => closed = true));
    try {
      view.setOnUrlRequestCallback(
        (s) => siteOf(Uri.tryParse(s) ?? Uri()) == 1,
      );
      view.launch(url);
      final elapsed = Stopwatch()..start();
      while (!closed &&
          !_disposed &&
          elapsed.elapsed < const Duration(seconds: 20)) {
        await Future<void>.delayed(const Duration(milliseconds: 180));
        if (closed || _disposed) break;
        final raw = await view
            .evaluateJavaScript(_document)
            .timeout(const Duration(seconds: 4));
        if (raw == null || raw == 'null' || raw.isEmpty) continue;
        final data = jsonDecode(raw) as Map;
        final uri = Uri.parse(data['url'] as String);
        if (siteOf(uri) != 1) throw const FormatException();
        if (data['verify'] == true) return Catalog(url, '')..verify = true;
        final html = data['html'] as String;
        if (html.length > 10 * 1024 * 1024) throw const FormatException();
        final page = await compute(decodePage, (uri.toString(), html));
        if (page.verify) return Catalog(url, '')..verify = true;
        return page
          ..agent = data['agent'] as String
          ..persist = false;
      }
      throw TimeoutException('WebView2 page did not finish');
    } finally {
      if (_page == view) {
        _page = null;
        if (!closed) view.close();
      }
    }
  }

  void dispose() {
    _disposed = true;
    _page?.close();
    _page = null;
    _anchor?.close();
    _anchor = null;
  }

  // Read only the requested document. A challenge always goes back to the
  // user through the visible verification window.
  static const _document = r'''(() => {
    if (location.protocol !== 'https:' || document.readyState === 'loading') return null;
    if (document.querySelector('#challenge-form,#cf-challenge-running') ||
        /^just a moment/i.test(document.title))
      return {url:location.href,verify:true};
    if (document.readyState !== 'complete' &&
        !document.querySelector('.thumbnail,.video-item,.video-card,#player,video[controls]')) return null;
    return {url:location.href,agent:navigator.userAgent,html:document.documentElement.outerHTML};
  })()''';
}
