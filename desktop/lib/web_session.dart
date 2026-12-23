import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:flutter/services.dart';
import 'package:veil/catalog.dart';

import 'windows_session.dart';

/// A visible, explicitly opened first-party session. Browser data stays in
/// the OS web view. Only the matching HTTPS site may use session headers.
class WebSession {
  WebSession(this.directory);
  final Directory directory;
  String get _folder => '${directory.path}\\WebView2';
  WindowsSession? _missav;
  Future<Catalog> load(String url) {
    final session = _missav;
    if (session != null && session.handles(url)) return session.read(url);
    return fetchPage(url);
  }

  void dispose() => _missav?.dispose();

  final _agents = <String, String>{};
  final _windowsCookies = <String, String>{};
  static const _session = MethodChannel('veil/desktop');
  Map<String, String>? media;
  bool _busy = false;
  bool get busy => _busy;

  String? agent(String url) => _agents[Uri.parse(url).origin];
  Future<String?> cookies(String url) async {
    final u = Uri.parse(url);
    if (siteOf(u) < 0 || !_agents.containsKey(u.origin)) return null;
    if (Platform.isWindows) return _windowsCookies[u.origin];
    try {
      return await _session
          .invokeMethod<String>('cookies', url)
          .timeout(const Duration(seconds: 3));
    } on PlatformException {
      return null;
    } on TimeoutException {
      return null;
    }
  }

  Future<bool> open(String url, {required bool player}) async {
    final start = Uri.parse(url);
    final site = siteOf(start);
    if (_busy || site < 0) return false;
    _busy = true;
    media = null;
    Timer? poll;
    try {
      if (!await WebviewWindow.isWebviewAvailable()) return false;
      final windowsMissav = Platform.isWindows && site == 1;
      if (windowsMissav) {
        final session = _missav ??= WindowsSession(_folder);
        if (!player) {
          await session.verify(url);
          return true;
        }
        await session.prepare();
      }
      final view = await WebviewWindow.create(
        configuration: CreateConfiguration(
          title: player ? 'Veil · 站点播放 · 关闭窗口返回' : 'Veil · 完成登录或验证后关闭窗口',
          userDataFolderWindows: _folder,
          denyCameraAndMicrophone: true,
          windowWidth: 960,
          titleBarHeight: 0,
          windowHeight: 720,
        ),
      );
      view.setOnUrlRequestCallback(
        (link) => siteOf(Uri.tryParse(link) ?? Uri()) == site,
      );
      bool checking = false, closed = false;
      Future<void> observe() async {
        if (closed || checking || view.isNavigating.value) return;
        checking = true;
        try {
          final raw = await view.evaluateJavaScript(_snapshot);
          if (raw == null || closed) return;
          dynamic data = jsonDecode(raw);
          if (data is String) data = jsonDecode(data);
          final current = Uri.parse(data['page']);
          if (siteOf(current) != site || current.origin != start.origin) return;
          final ua = data['agent'] as String;
          if (ua.contains(RegExp(r'[\r\n]'))) return;
          _agents[current.origin] = ua;
          if (Platform.isWindows && !windowsMissav) {
            // WebView2 exposes the store only while its window is alive.
            final list = await view.getAllCookies();
            _windowsCookies[current.origin] = list
                .where((c) {
                  final domain = c.domain.toLowerCase();
                  return (domain == current.host ||
                          (domain.startsWith('.') &&
                              (current.host == domain.substring(1) ||
                                  current.host.endsWith(domain)))) &&
                      c.path == '/' &&
                      !c.value.contains(RegExp(r'[\r\n;]'));
                })
                .map((c) => '${c.name}=${c.value}')
                .join('; ');
          }
          if (player &&
              site == 1 &&
              current.path == start.path &&
              data['stream'] is String) {
            media = {'agent': ua, 'url': data['stream']};
          }
        } catch (_) {
          // A redirect or a window closing can interrupt a snapshot.
        } finally {
          checking = false;
        }
      }

      view.launch(url);
      poll = Timer.periodic(
        const Duration(milliseconds: 900),
        (_) => observe(),
      );
      await view.onClose;
      closed = true;
      return true;
    } on PlatformException {
      return false;
    } finally {
      poll?.cancel();
      _busy = false;
    }
  }

  static const _snapshot = r'''(()=>{
    const video=document.querySelector('video.player,video#video,main video:not(.preview)');
    const stream=video && video.currentTime>0 ?
      [video.currentSrc,...performance.getEntriesByType('resource').map(r=>r.name)]
        .filter(s=>/\.m3u8(?:\?|$)/i.test(s)&&!/preview|trailer|\/ads\//i.test(s))
        .sort((a,b)=>Number(/\/(master|playlist)\.m3u8/i.test(b))-Number(/\/(master|playlist)\.m3u8/i.test(a)))[0] : null;
    return JSON.stringify({page:location.href,agent:navigator.userAgent,stream});
  })()''';
}
