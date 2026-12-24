import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:veil/catalog.dart';
import 'package:veil/prefs.dart' show privateMode;

/// After a manual visit, use that site's own browser store for catalog reads.
/// Never export cookies or infer success from a window closing.
class WebSession {
  WebSession(
    this.directory, {
    this.create = WebviewWindow.create,
    bool? windows,
    Iterable<int> restored = const [],
    this.remember,
  }) : windows = windows ?? Platform.isWindows {
    _sites.addAll(restored.where((i) => i == 0 || i == 1));
  }
  final void Function(int)? remember;
  final _pending = <int>{};
  final Directory directory;
  final bool windows;
  final Future<Webview> Function({CreateConfiguration? configuration}) create;
  static const _channel = MethodChannel('veil/desktop');
  final _sites = <int>{};
  Webview? _anchor, _visible, _page;
  bool _disposed = false, _busy = false;
  bool get busy => _busy;
  Map<String, String>? media;
  Future<void> _queue = Future.value();

  Future<Webview> _window({String? title}) async {
    final view = await create(
      configuration: CreateConfiguration(
        title: title ?? 'Veil',
        openHidden: title == null,
        titleBarHeight: 0,
        userDataFolderWindows: '${directory.path}\\WebView2',
        denyCameraAndMicrophone: true,
        windowWidth: 960,
        windowHeight: 720,
      ),
    );
    if (_disposed) {
      view.close();
      throw StateError('Session closed');
    }
    return view;
  }

  static int _site(String url) => siteOf(Uri.tryParse(url) ?? Uri());
  bool handles(String url) => !_disposed && _sites.contains(_site(url));

  Future<void>? _starting;
  Future<void> _prepare() =>
      _starting ??= _ensureAnchor().whenComplete(() => _starting = null);
  Future<void> _ensureAnchor() async {
    // WebView2 may drop session-only cookies when its last window closes.
    if (windows && _anchor == null) {
      final anchor = await _window();
      _anchor = anchor;
      unawaited(
        anchor.onClose.then((_) {
          if (_anchor == anchor) {
            _anchor = null;
            _sites.clear();
          }
        }),
      );
    }
  }

  Future<bool> open(String url, {required bool player}) async {
    final site = _site(url);
    if (site < 0 || _busy || _disposed) return false;
    _busy = true;
    media = null;
    Timer? poll;
    try {
      await _prepare();
      final view = await _window(
        title: player
            ? 'Veil · 站点播放 · 关闭窗口返回'
            : 'Veil · 请手动验证，看到站点内容后关闭本窗口，主窗口将自动刷新',
      );
      _visible = view;
      view.setOnUrlRequestCallback((s) => _site(s) == site);
      view.launch(url);
      if (player && site == 1) {
        bool checking = false;
        poll = Timer.periodic(const Duration(milliseconds: 900), (_) async {
          if (checking || view.isNavigating.value) return;
          checking = true;
          try {
            final raw = await view.evaluateJavaScript(_snapshot);
            if (raw == null || _visible != view) return;
            final data = _decode(raw);
            final current = Uri.parse(data['page']);
            final start = Uri.parse(url);
            final ua = data['agent'] as String;
            if (current.origin == start.origin &&
                current.path == start.path &&
                !ua.contains(RegExp(r'[\r\n]')) &&
                data['stream'] is String) {
              media = {'agent': ua, 'url': data['stream']};
            }
          } catch (_) {
            // The player can navigate or close while the snapshot is pending.
          } finally {
            checking = false;
          }
        });
      }
      await view.onClose;
      if (_disposed) return false;
      _sites.add(site);
      if (!privateMode) _pending.add(site);
      return true;
    } on PlatformException {
      return false;
    } finally {
      poll?.cancel();
      _visible = null;
      _busy = false;
    }
  }

  Future<Catalog> load(String url) {
    if (_disposed) throw StateError('Session closed');
    if (!handles(url)) return fetchPage(url);
    final request = _queue.then((_) => _read(url));
    _queue = request.then<void>((_) {}, onError: (Object _) {});
    return request;
  }

  static Map _decode(String raw) {
    final value = jsonDecode(raw);
    return (value is String ? jsonDecode(value) : value) as Map;
  }

  Future<Catalog> _read(String url) async {
    if (!handles(url)) throw StateError('Session closed');
    final site = _site(url);
    await _prepare();
    final view = windows ? await _window() : null;
    _page = view;
    try {
      if (view != null) {
        view.setOnUrlRequestCallback((s) => _site(s) == site);
        view.launch(url);
      } else {
        await _channel.invokeMethod<void>('openPage', url);
      }
      final elapsed = Stopwatch()..start();
      while (!_disposed && elapsed.elapsed < const Duration(seconds: 20)) {
        await Future<void>.delayed(const Duration(milliseconds: 180));
        if (_disposed) break;
        final raw =
            await (view != null
                    ? view.evaluateJavaScript(_document)
                    : _channel.invokeMethod<String>('readPage', _document))
                .timeout(const Duration(seconds: 4));
        if (raw == null || raw == 'null' || raw.isEmpty) continue;
        final data = _decode(raw);
        final address = data['url'] as String;
        if (_site(address) != site) throw const FormatException();
        if (data['verify'] == true) return Catalog(url, '')..verify = true;
        final html = data['html'] as String;
        if (html.length > 10 * 1024 * 1024) throw const FormatException();
        final page = await compute(decodePage, (address, html));
        if (page.verify) return Catalog(url, '')..verify = true;
        if ((page.video || page.entries.isNotEmpty) &&
            _pending.remove(site) &&
            !privateMode) {
          remember?.call(site);
        }
        return page
          ..agent = data['agent'] as String
          ..persist = false;
      }
      throw TimeoutException('Browser did not finish loading');
    } finally {
      if (!_disposed) {
        if (view != null) {
          view.close();
        } else {
          await _channel.invokeMethod<void>('closePage');
        }
      }
      _page = null;
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _visible?.close();
    _page?.close();
    _anchor?.close();
    if (!windows && _sites.isNotEmpty) {
      unawaited(_channel.invokeMethod<void>('closePage'));
    }
    _sites.clear();
  }

  static const _document = r'''(() => {
    if(location.protocol !== 'https:' || document.readyState === 'loading') return null;
    if(document.querySelector('#challenge-form,#cf-challenge-running') ||
       /^just a moment/i.test(document.title))
      return JSON.stringify({url:location.href,verify:true});
    if(document.readyState !== 'complete' &&
       !document.querySelector('.thumbnail,.video-item,.video-card,#player,video[controls],.videoBox,.videoblock,.mainChannels,.modelLi')) return null;
    return JSON.stringify({url:location.href,agent:navigator.userAgent,html:document.documentElement.outerHTML});
  })()''';

  static const _snapshot = r'''(()=>{
    const video=document.querySelector('video.player,video#video,main video:not(.preview)');
    const stream=video && video.currentTime>0 ?
      [video.currentSrc,...performance.getEntriesByType('resource').map(r=>r.name)]
        .filter(s=>/\.m3u8(?:\?|$)/i.test(s)&&!/preview|trailer|\/ads\//i.test(s))
        .sort((a,b)=>Number(/\/(master|playlist)\.m3u8/i.test(b))-Number(/\/(master|playlist)\.m3u8/i.test(a)))[0] : null;
    return JSON.stringify({page:location.href,agent:navigator.userAgent,stream});
  })()''';
}
