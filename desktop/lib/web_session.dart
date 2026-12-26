import 'package:veil/player_snapshot.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:veil/catalog.dart';
import 'package:veil/startup.dart';
import 'package:veil/library.dart' show Bookmark, Kind;
import 'package:veil/prefs.dart' show privateMode;

/// After a manual visit, use that site's own browser store for catalog reads.
/// Catalog navigation stays inside the browser. Only media uses scoped cookies.
class WebSession {
  WebSession(
    this.directory, {
    this.create = WebviewWindow.create,
    bool? windows,
    Iterable<int> restored = const [],
    this.remember,
    Iterable<int> attempted = const [],
    this.fetch = fetchPage,
  }) : windows = windows ?? Platform.isWindows {
    _pending.addAll(attempted.where((i) => i == 0 || i == 1));
    _sites.addAll(restored.where((i) => i == 0 || i == 1));
  }
  final void Function(int)? remember;
  final Future<Catalog> Function(String) fetch;
  final _pending = <int>{};
  final Directory directory;
  final bool windows;
  final Future<Webview> Function({CreateConfiguration? configuration}) create;
  static const _channel = MethodChannel('veil/desktop');
  final _sites = <int>{};
  Webview? _anchor, _visible;
  Future<bool>? _profileExists;
  bool get _browserStarted => _anchor != null || _starting != null;
  String get _profilePath => '${directory.path}\\WebView2';
  bool _hasDocument = false;
  bool _disposed = false, _busy = false;
  bool get busy => _busy || _clearing;
  Map<String, String>? media;
  Future<void> _queue = Future.value();

  Future<Webview> _window({String? title}) async {
    _profileExists = null;
    final view = await create(
      configuration: CreateConfiguration(
        title: title ?? 'Veil',
        openHidden: title == null,
        titleBarHeight: 0,
        userDataFolderWindows: _profilePath,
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
      _hasDocument = false;
      unawaited(
        anchor.onClose.then((_) {
          if (_anchor == anchor) {
            _anchor = null;
            // Losing a window does not invalidate persisted browser routing.
          }
        }),
      );
    }
  }

  Future<bool> open(String url, {required bool player}) async {
    final site = _site(url);
    if (site < 0 || _clearing || _busy || _disposed) return false;
    _busy = true;
    media = null;
    Timer? poll;
    try {
      await _prepare();
      final title = player ? 'Veil · 站点播放 · 关闭窗口返回' : 'Veil · 手动验证后关闭窗口返回';
      final view = windows ? await _window(title: title) : null;
      _visible = view;
      final Future<void> closed;
      if (view != null) {
        view.setOnUrlRequestCallback((s) => _site(s) == site || _challenge(s));
        view.launch(url);
        closed = view.onClose;
      } else {
        closed = _channel.invokeMethod<void>('showSite', [url, title]);
      }
      if (player && site == 1) {
        Future<void>? pending;
        Future<void> observe() async {
          try {
            final info = await _stream(view, url, visible: true);
            if (_visible == view && info != null) {
              media = info;
              poll?.cancel();
            }
          } catch (_) {
            // A navigation or close can end a script evaluation.
          }
        }

        void check() {
          if (media != null ||
              pending != null ||
              view?.isNavigating.value == true ||
              _visible != view) {
            return;
          }
          pending = observe().whenComplete(() => pending = null);
        }

        view?.isNavigating.addListener(check);
        poll = Timer.periodic(
          const Duration(milliseconds: 250),
          (_) => check(),
        );
        check();
        try {
          await closed;
        } finally {
          poll.cancel();
          view?.isNavigating.removeListener(check);
        }
        // _stream already bounds an in-flight sample to one second.
        await pending;
      } else {
        await closed;
      }
      if (_disposed) return false;
      // One tentative browser read. Only usable content promotes a site.
      _pending.add(site);
      return true;
    } on PlatformException {
      return false;
    } finally {
      poll?.cancel();
      _visible = null;
      _busy = false;
    }
  }

  Future<Map<String, String>?> _stream(
    Webview? view,
    String url, {
    bool visible = false,
  }) async {
    final raw =
        await (view != null
                ? view.evaluateJavaScript(playerSnapshot)
                : _channel.invokeMethod<String>(
                    visible ? 'readSite' : 'readPage',
                    playerSnapshot,
                  ))
            .timeout(const Duration(seconds: 1));
    if (raw == null || raw.isEmpty || raw == 'null') return null;
    final data = _decode(raw);
    final current = Uri.tryParse(data['page'] as String? ?? '');
    if (!visible &&
        data['error'] == 'verify' &&
        current != null &&
        (siteOf(current) == 1 || _challenge(current.toString())))
      return {'error': 'verify'};
    final candidate = data['stream'];
    final agent = data['agent'];
    if (current == null ||
        siteOf(current) != 1 ||
        !listEquals(missavParts(current), missavParts(Uri.parse(url))) ||
        candidate is! String ||
        agent is! String ||
        agent.contains(RegExp(r'[\r\n]')))
      return null;
    final uri = Uri.tryParse(candidate);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.userInfo.isNotEmpty ||
        uri.port != 443 ||
        !uri.path.toLowerCase().endsWith('.m3u8') ||
        RegExp(
          'preview|trailer|/ads/',
          caseSensitive: false,
        ).hasMatch(uri.path) ||
        (siteOf(uri) != 1 &&
            uri.host != 'surrit.com' &&
            !uri.host.endsWith('.surrit.com')))
      return null;
    return {'url': candidate, 'agent': agent};
  }

  static bool _challenge(String raw) {
    final uri = Uri.tryParse(raw);
    return uri != null &&
        uri.scheme == 'https' &&
        uri.port == 443 &&
        uri.userInfo.isEmpty &&
        uri.host == 'challenges.cloudflare.com';
  }

  int _generation = 0;
  Future<String?> mediaCookies(Uri uri) async {
    if (_disposed ||
        _clearing ||
        uri.scheme != 'https' ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty)
      return null;
    final generation = _generation;
    final String? value;
    if (windows) {
      // A fresh installation has no profile to query. A persisted profile
      // remains authoritative even if catalog routing metadata is missing.
      if (!_browserStarted) {
        final exists = await (_profileExists ??= Directory(
          _profilePath,
        ).exists());
        if (!exists && !_browserStarted) return null;
      }
      if (_disposed || _clearing || generation != _generation) return null;
      await _prepare();
      final anchor = _anchor;
      if (anchor == null || generation != _generation) return null;
      final cookies = await anchor.getAllCookies();
      final now = DateTime.now();
      cookies.removeWhere(
        (c) =>
            !matchesCookie(uri, c.domain, c.path) ||
            (!c.sessionOnly && c.expires != null && !c.expires!.isAfter(now)),
      );
      cookies.sort((a, b) => b.path.length.compareTo(a.path.length));
      value = cookies.map((c) => '${c.name}=${c.value}').join('; ');
    } else {
      value = await _channel.invokeMethod<String>(
        'mediaCookies',
        uri.toString(),
      );
    }
    return _disposed || generation != _generation ? null : value;
  }

  bool _clearing = false;
  Future<void> clear() async {
    if (_busy || _disposed || _clearing) throw StateError('Browser busy');
    _clearing = true;
    _generation++;
    try {
      await _queue;
      if (windows) {
        final anchor = _anchor;
        _anchor = null;
        if (anchor != null) {
          anchor.close();
          await anchor.onClose.timeout(const Duration(seconds: 5));
        }
        _profileExists = null;
        final path = _profilePath;
        await WebviewWindow.clearAll(userDataFolderWindows: path);
        if (await Directory(path).exists()) throw StateError('Profile in use');
      } else {
        await _channel.invokeMethod<void>('clearSite');
      }
      media = null;
      _sites.clear();
      _pending.clear();
    } finally {
      _clearing = false;
    }
  }

  Future<Catalog> load(String url) async {
    if (_disposed || _clearing) throw StateError('Session closed');
    Catalog? fallback;
    if (!handles(url) && !_pending.contains(_site(url))) {
      final direct = await fetch(url);
      if (_clearing || _disposed) throw StateError('Session closed');
      if (!direct.verify && direct.video) startupMemory.restore(direct);
      if (!direct.verify &&
          (_site(direct.url) != 1 ||
              !direct.video ||
              direct.sources.isNotEmpty)) {
        return direct;
      }
      fallback = direct;
      url = direct.url;
    }
    final request = _queue.then((_) => _read(url));
    _queue = request.then<void>((_) {}, onError: (Object _) {});
    try {
      final page = await request;
      if (fallback != null &&
          !fallback.verify &&
          !page.verify &&
          (!page.video ||
              !listEquals(
                missavParts(Uri.parse(page.url)),
                missavParts(Uri.parse(url)),
              ))) {
        return fallback..sourceIssue = 'missing';
      }
      return page;
    } catch (_) {
      if (fallback != null) return fallback..sourceIssue = 'engine';
      rethrow;
    }
  }

  static Map _decode(String raw) {
    final value = jsonDecode(raw);
    return (value is String ? jsonDecode(value) : value) as Map;
  }

  Future<Map<String, String>?> resolve(String url) async {
    if (_site(url) != 1 || _disposed || _clearing) return null;
    final request = _queue.then((_) => _read(url, probeOnly: true));
    _queue = request.then<void>((_) {}, onError: (Object _) {});
    try {
      final page = await request;
      if (page.verify) return {'error': 'verify'};
      final src = page.sources['自动'];
      if (src == null) return {'error': 'missing'};
      return {'url': src, 'agent': page.agent!};
    } on TimeoutException {
      return {'error': 'timeout'};
    } catch (_) {
      return {'error': 'engine'};
    }
  }

  Future<Catalog> _read(String url, {bool probeOnly = false}) async {
    if (_disposed || _site(url) < 0) {
      throw StateError('Session closed');
    }
    final site = _site(url);
    final attempted = _pending.remove(site);
    await _prepare();
    // Reuse the Windows profile anchor. Mark the outgoing document so a
    // slow navigation cannot return the previous page to the next reader.
    final view = windows ? _anchor : null;
    bool reusable = false;
    try {
      if (view != null) {
        view.setOnUrlRequestCallback((s) => _site(s) == site || _challenge(s));
        if (_hasDocument) {
          await view
              .evaluateJavaScript('document.__veilRetired=true')
              .timeout(const Duration(seconds: 2));
        }
        _hasDocument = true;
        view.launch(url);
      } else {
        await _channel.invokeMethod<void>('openPage', url);
      }
      if (probeOnly) {
        final result = Catalog(url, '')
          ..video = true
          ..persist = false;
        final watch = Stopwatch()..start();
        while (!_disposed && watch.elapsedMilliseconds < 8000) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
          if (_disposed) break;
          try {
            final info = await _stream(view, url);
            if (info == null) continue;
            if (info['error'] == 'verify') {
              result.verify = true;
              break;
            }
            result.sources['自动'] = info['url']!;
            result.agent = info['agent'];
            break;
          } on TimeoutException {
            continue;
          } on PlatformException {
            continue;
          }
        }
        reusable = true;
        return result;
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
        final challenge = _challenge(address);
        if (!challenge && _site(address) != site) throw const FormatException();
        if (challenge || data['verify'] == true) {
          reusable = true;
          return Catalog(url, '')..verify = true;
        }
        final html = data['html'] as String;
        if (html.length > 10 * 1024 * 1024) throw const FormatException();
        final watch = Stopwatch()..start();
        // Sample the main player while the HTML isolate builds the catalog.
        final early =
            site == 1 &&
                Bookmark.parse(address, '')?.kind == Kind.video &&
                !startupMemory.contains(address)
            ? _stream(view, address).catchError((Object _) => null)
            : null;
        final page = await compute(decodePage, (address, html));
        if (page.verify) {
          reusable = true;
          return Catalog(url, '')..verify = true;
        }
        if (site == 1 && page.video) startupMemory.restore(page);
        if (site == 1 && page.video && page.sources.isEmpty) {
          // Allow a late, already requested main playlist. Never start playback
          // or interact with login/verification controls on the user's behalf.
          final wait = Stopwatch()..start();
          var first = early;
          while (!_disposed && wait.elapsedMilliseconds < 2500) {
            try {
              final remaining =
                  const Duration(milliseconds: 2500) - wait.elapsed;
              final probe = first ?? _stream(view, address);
              first = null;
              final info = await probe.timeout(remaining);
              if (info?['error'] == 'verify')
                return Catalog(url, '')..verify = true;
              if (info != null) {
                page.sources['自动'] = info['url']!;
                break;
              }
            } catch (_) {
              // A navigation can temporarily interrupt script evaluation.
            }
            final left = 2500 - wait.elapsedMilliseconds;
            if (left <= 0) break;
            await Future<void>.delayed(
              Duration(
                milliseconds: left.clamp(
                  1,
                  wait.elapsedMilliseconds < 800 ? 100 : 250,
                ),
              ),
            );
          }
          page.probeMs = watch.elapsedMilliseconds;
          if (page.sources.isEmpty) {
            page.sourceIssue = 'missing';
          }
        }
        if (page.video || page.entries.isNotEmpty) {
          final fresh = _sites.add(site);
          if ((fresh || attempted) && !privateMode) remember?.call(site);
        }
        reusable = true;
        return page
          ..agent = page.agent ?? data['agent'] as String
          ..persist = false;
      }
      throw TimeoutException('Browser did not finish loading');
    } finally {
      if (!_disposed) {
        if (view != null) {
          if (!reusable) {
            if (_anchor == view) _anchor = null;
            view.close();
          } else {
            try {
              await view
                  .evaluateJavaScript(
                    """(()=>{window.stop();document.querySelectorAll('video,audio').forEach(v=>{
                      v.pause(); v.removeAttribute('src'); v.replaceChildren(); v.load();
                    });document.open();document.close();document.__veilRetired=true;return true;})()""",
                  )
                  .timeout(const Duration(seconds: 1));
            } catch (_) {
              if (_anchor == view) _anchor = null;
              view.close();
            }
          }
        } else {
          await _channel.invokeMethod<void>('closePage');
        }
      }
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _visible?.close();
    _anchor?.close();
    if (!windows && _sites.isNotEmpty) {
      unawaited(_channel.invokeMethod<void>('closePage'));
    }
    _sites.clear();
  }

  static const _document = r'''(() => {
    if(document.__veilRetired || location.protocol !== 'https:' || document.readyState === 'loading') return null;
    if(document.querySelector('#challenge-form,#cf-challenge-running,#challenge-stage,form[action*="/cdn-cgi/challenge-platform/"]') ||
       /^(just a moment|attention required!.*cloudflare|verify you are human)/i.test(document.title.trim()))
      return JSON.stringify({url:location.href,verify:true});
    if(document.readyState !== 'complete' &&
       !document.querySelector('.thumbnail,.video-item,.video-card,#player,video[controls],.videoBox,.videoblock,.mainChannels,.modelLi')) return null;
    return JSON.stringify({url:location.href,agent:navigator.userAgent,html:document.documentElement.outerHTML});
  })()''';
}

// WebView2 marks domain cookies with a leading dot. Host-only cookies must
// never be widened to subdomains. Only TLS destinations are eligible.
bool matchesCookie(Uri uri, String domain, String path) {
  final d = domain.toLowerCase();
  if (uri.scheme != 'https' || d.isEmpty || d == '.') return false;
  final host = d.startsWith('.')
      ? uri.host == d.substring(1) || uri.host.endsWith(d)
      : uri.host == d;
  final p = uri.path.isEmpty ? '/' : uri.path;
  return host &&
      (path.isEmpty ||
          p == path ||
          p.startsWith(path.endsWith('/') ? path : '$path/'));
}
