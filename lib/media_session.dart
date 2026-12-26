import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'catalog.dart';
import 'startup.dart';

/// Restrict credentialed requests to the originating service and its media CDN.
bool mediaDestination(int site, Uri uri) {
  if (site < 0 ||
      site > 1 ||
      uri.scheme != 'https' ||
      uri.userInfo.isNotEmpty ||
      uri.port != 443 ||
      uri.host.isEmpty)
    return false;
  final cdn = site == 0 ? 'phncdn.com' : 'surrit.com';
  return siteOf(uri) == site || uri.host == cdn || uri.host.endsWith('.$cdn');
}

/// Each native handle gets a loopback listener with opaque, pre-registered
/// paths. The decoder never gets an upstream cookie or a generic proxy URL.
class MediaSession {
  MediaSession._(
    this._server,
    this._allowed,
    this._cookies,
    this._headers,
    this._client,
    this._poolKey,
    this._stamp,
    this.timing,
  );
  final HttpServer _server;
  final bool Function(Uri) _allowed;
  final Future<String?> Function(Uri) _cookies;
  final Map<String, String> _headers;
  final HttpClient _client;
  final String? _poolKey;
  final int _stamp;
  final StartupAttempt? timing;
  int _busy = 0;
  final _pending = <Uri, Future<String?>>{};
  Future<String?> _lookup(Uri url) => _pending.putIfAbsent(url, () {
    final t = timing;
    final start = t?.elapsed ?? 0;
    return Future.sync(
      () => _cookies(url),
    ).timeout(const Duration(seconds: 2)).whenComplete(() {
      _pending.remove(url);
      if (t != null && t.measuring) {
        t.lookups++;
        t.cookies += t.elapsed - start;
      }
    });
  });
  final _targets = <String, Uri>{};
  final _paths = <Uri, String>{};
  final _random = Random.secure();
  bool _closed = false;
  bool _credentialed = false;
  bool _denied = false;
  void Function()? onEntryDenied;
  bool get anonymousDenial => _denied && !_credentialed;
  late final Uri local;

  static Future<MediaSession> open(
    Uri source, {
    required bool Function(Uri) allowed,
    required Future<String?> Function(Uri) cookies,
    required Map<String, String> headers,
    StartupAttempt? timing,
  }) async {
    if (!allowed(source)) throw ArgumentError('Unsupported media origin');
    final stamp = timing?.trace.epoch ?? startupMemory.epoch;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final poolKey =
        source.scheme == 'https' && timing != null && startupMemory.valid(stamp)
        ? source.origin
        : null;
    final session = MediaSession._(
      server,
      allowed,
      cookies,
      headers,
      startupMemory.take(poolKey),
      poolKey,
      stamp,
      timing,
    );
    session._client
      ..autoUncompress = false
      ..connectionTimeout = const Duration(seconds: 10);
    session.local = Uri.parse(session._register(source));
    server.listen(session._serve, onError: (Object _) {});
    return session;
  }

  String _register(Uri url) {
    if (!_allowed(url)) throw const FormatException('Unexpected media origin');
    return _paths.putIfAbsent(url, () {
      if (_paths.length >= 50000)
        throw const FormatException('Playlist too large');
      final key = base64Url.encode(
        List.generate(24, (_) => _random.nextInt(256)),
      );
      final suffix =
          RegExp(r'\.[a-zA-Z0-9]{1,6}$').firstMatch(url.path)?[0] ?? '';
      final path = '/$key$suffix';
      _targets[path] = url;
      return 'http://127.0.0.1:${_server.port}$path';
    });
  }

  static final _attr = RegExp(r'([,:] *[\w-]*URI=")([^"]+)"');
  String _playlist(Uri base, String body) {
    String link(String raw) => _register(base.resolve(raw).removeFragment());
    return const LineSplitter()
            .convert(body)
            .map((line) {
              final value = line.trim();
              if (value.isEmpty) return '';
              if (!value.startsWith('#')) return link(value);
              return value.replaceAllMapped(
                _attr,
                (m) => '${m[1]}${link(m[2]!)}"',
              );
            })
            .join('\n') +
        '\n';
  }

  Future<HttpClientResponse> _fetch(HttpRequest input, Uri url) async {
    String? cookie;
    bool lookupFailed = false;
    try {
      cookie = await _lookup(url);
    } catch (_) {
      lookupFailed = true;
    }
    final response = await _send(input, url, cookie);
    // Only repeat a refused request if a failed lookup recovers and actually
    // provides credentials. Public streams and genuine denials stay single-shot.
    if (lookupFailed &&
        !_closed &&
        (response.statusCode == 401 || response.statusCode == 403)) {
      try {
        cookie = await _lookup(url);
      } catch (_) {
        return response;
      }
      if (cookie != null && cookie.isNotEmpty) {
        await response.listen(null).cancel();
        return _send(input, url, cookie);
      }
    }
    return response;
  }

  Future<HttpClientResponse> _send(
    HttpRequest input,
    Uri url,
    String? cookie,
  ) async {
    if (cookie != null && cookie.isNotEmpty) {
      _credentialed = true;
    }
    if (_closed) throw const HttpException('Closed');
    if (timing?.measuring == true) timing!.requests++;
    final req = await _client.openUrl(input.method, url);
    req.followRedirects = false;
    req.headers.set('Accept-Encoding', 'identity');
    for (final e in _headers.entries) {
      if (const {
        'origin',
        'user-agent',
        'referer',
      }.contains(e.key.toLowerCase())) {
        final ref = Uri.tryParse(e.value);
        req.headers.set(
          e.key,
          e.key.toLowerCase() == 'referer' &&
                  ref != null &&
                  ref.hasAuthority &&
                  ref.origin != url.origin
              ? '${ref.origin}/'
              : e.value,
        );
      }
    }
    if (cookie != null && cookie.isNotEmpty) req.headers.set('Cookie', cookie);
    final range = input.headers.value('Range');
    if (range != null && !url.path.toLowerCase().endsWith('.m3u8'))
      req.headers.set('Range', range);
    try {
      return await req.close().timeout(const Duration(seconds: 20));
    } on TimeoutException {
      req.abort();
      rethrow;
    }
  }

  Future<void> _serve(HttpRequest request) async {
    _busy++;
    bool refusedEntry = false;
    final out = request.response;
    try {
      var url = _targets[request.uri.path];
      if (url == null ||
          request.headers.host != '127.0.0.1' ||
          !const {'GET', 'HEAD'}.contains(request.method) ||
          request.headers.value('Origin') != null) {
        out.statusCode = 404;
        return;
      }
      for (int hop = 0; hop <= 5; hop++) {
        if (_closed || !_allowed(url!))
          throw const HttpException('Invalid destination');
        final response = await _fetch(request, url);
        if (response.isRedirect) {
          final next = response.headers.value('location');
          await response.drain<void>().timeout(const Duration(seconds: 5));
          if (next == null) throw const HttpException('Missing location');
          url = url.resolve(next);
          continue;
        }
        out.headers.set('Cache-Control', 'no-store');
        out.statusCode = response.statusCode;
        if (response.statusCode == 401 || response.statusCode == 403) {
          _denied = true;
          refusedEntry =
              request.method == 'GET' &&
              request.uri.path == local.path &&
              anonymousDenial;
          if (timing?.measuring == true) timing!.status = response.statusCode;
        }
        if (response.statusCode < 200 || response.statusCode >= 300) {
          await response.listen(null).cancel();
          return;
        }
        final mime = response.headers.contentType?.mimeType.toLowerCase() ?? '';
        final playlist =
            url.path.toLowerCase().endsWith('.m3u8') ||
            mime.contains('mpegurl');
        if (playlist) {
          out.headers.contentType = ContentType(
            'application',
            'vnd.apple.mpegurl',
          );
          if (request.method == 'HEAD') {
            await response.drain<void>();
            return;
          }
          final bytes = <int>[];
          final stream = response.headers.value('content-encoding') == 'gzip'
              ? gzip.decoder.bind(response)
              : response;
          await for (final chunk in stream.timeout(
            const Duration(seconds: 15),
          )) {
            if (bytes.length + chunk.length > 4 * 1024 * 1024)
              throw const FormatException('Playlist too large');
            bytes.addAll(chunk);
          }
          final data = utf8.encode(_playlist(url, utf8.decode(bytes)));
          if (timing?.measuring == true) timing!.playlist ??= timing!.elapsed;
          out.contentLength = data.length;
          out.add(data);
        } else {
          for (final name in [
            'content-type',
            'content-range',
            'accept-ranges',
            'content-length',
          ]) {
            final value = response.headers.value(name);
            if (value != null) out.headers.set(name, value);
          }
          if (timing?.measuring == true && request.method == 'GET')
            timing!.media ??= timing!.elapsed;
          out.bufferOutput = false;
          await out.addStream(response.timeout(const Duration(seconds: 30)));
        }
        return;
      }
      out.statusCode = 502;
    } catch (_) {
      try {
        out.statusCode = 502;
      } catch (_) {}
    } finally {
      try {
        await out.close();
      } catch (_) {}
      _busy--;
      if (refusedEntry && !_closed && anonymousDenial) onEntryDenied?.call();
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _paths.clear();
    _targets.clear();
    startupMemory.release(_stamp, _busy == 0 ? _poolKey : null, _client);
    unawaited(_server.close(force: true));
  }
}
