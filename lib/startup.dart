import 'dart:io';

import 'catalog.dart';
import 'prefs.dart';

/// One page visit. Times are monotonic; attempts never contain URLs or tokens.
class StartupTrace {
  // Capture before detail lookup, not when a decoder eventually opens.
  final epoch = startupMemory.epoch;
  bool get current => epoch == startupMemory.epoch;
  final watch = Stopwatch()..start();
  int get now => watch.elapsedMilliseconds;
  int? detail, resolve;
  int? _refreshStart, _refreshDetail;
  bool beginRefresh() {
    if (!current || !hit || _refreshStart != null) return false;
    _refreshStart = now;
    parallel = false;
    resolve = null;
    return true;
  }

  void detailReady() {
    if (_refreshStart == null) {
      detail = now;
    } else {
      _refreshDetail = now - _refreshStart!;
    }
  }

  bool parallel = false, hit = false;
  final attempts = <StartupAttempt>[];
  StartupAttempt begin() {
    if (attempts.length == 5) attempts.removeAt(0);
    final attempt = StartupAttempt(this);
    attempts.add(attempt);
    return attempt;
  }

  String report() => [
    if (detail != null) '详情加载  $detail ms',
    if (hit) '播放源  内存命中',
    if (_refreshStart != null) '重新获取播放源  ·  页面进入后 $_refreshStart ms 开始',
    if (_refreshDetail != null) '重新加载详情  $_refreshDetail ms',
    if (resolve != null) '动态解析  $resolve ms${parallel ? '（与详情重叠）' : ''}',
    for (final a in attempts) a.report(),
    '各阶段可能重叠。直连由系统播放器请求，不提供分片明细。',
  ].join('\n\n');
}

class StartupAttempt {
  StartupAttempt(this.trace) : start = trace.now;
  final StartupTrace trace;
  final int start;
  String path = '准备中';
  int? ready, prepared, advance, failed, frame, playlist, media, status;
  int requests = 0, cookies = 0, lookups = 0;
  int get elapsed => trace.now - start;
  bool get measuring => advance == null && failed == null;
  String report() => [
    '$path  ·  页面进入后 $start ms 开始',
    if (requests > 0) '上游请求 $requests 次，Cookie 查询 $lookups 次共 $cookies ms',
    if (playlist != null) '首份列表  $playlist ms',
    if (media != null) '首个媒体响应  $media ms',
    if (status != null) '上游 HTTP $status',
    if (ready != null) '播放器就绪  $ready ms',
    if (prepared != null) '定位准备完成  $prepared ms',
    if (frame != null) 'Media3 创建至首帧  $frame ms',
    if (failed != null) '打开失败  $failed ms',
    if (advance != null) '首次进度推进  $advance ms（从页面进入共 ${start + advance!} ms）',
    if (measuring) '等待播放进度  $elapsed ms',
  ].join('\n');
}

/// Only successful playback seeds these hints. Session and privacy changes
/// invalidate both the entries and any outstanding writers.
final startupMemory = StartupMemory();

class StartupMemory {
  int epoch = 0;
  StartupMemory({int Function()? now}) : _now = now ?? _elapsed;
  static final _clock = Stopwatch()..start();
  static int _elapsed() => _clock.elapsedMilliseconds;
  final int Function() _now;
  final _sources = <String, ({int until, String url, String? agent})>{};
  final _routes = <String, int>{};
  final _clients = <String, HttpClient>{};
  void clear() {
    epoch++;
    _routes.clear();
    _sources.clear();
    for (final c in _clients.values) {
      c.close(force: true);
    }
    _clients.clear();
  }

  bool valid(int stamp) => stamp == epoch && !privateMode;
  void evict(String page) => _sources.remove(page);
  bool contains(String page) {
    final value = _sources[page];
    if (value == null || privateMode) return false;
    if (value.until > _now()) return true;
    evict(page);
    return false;
  }

  bool restore(Catalog page) {
    if (!page.video ||
        page.verify ||
        page.sources.isNotEmpty ||
        !contains(page.url))
      return false;
    final entry = _sources[page.url]!;
    page.sourceCached = true;
    page.sources['自动'] = entry.url;
    page.agent = entry.agent;
    return true;
  }

  void remember(int stamp, String page, String url, String? agent) {
    if (!valid(stamp) || siteOf(Uri.parse(page)) != 1) return;
    final src = Uri.parse(url);
    if (src.scheme != 'https' ||
        src.port != 443 ||
        src.userInfo.isNotEmpty ||
        !(src.host == 'surrit.com' || src.host.endsWith('.surrit.com')) ||
        !src.path.toLowerCase().endsWith('.m3u8'))
      return;
    _sources[page] = (url: url, agent: agent, until: _now() + 60000);
    if (_sources.length > 8) _sources.remove(_sources.keys.first);
  }

  bool prefer(String key) => !privateMode && (_routes[key] ?? 0) > _now();
  void route(int stamp, String key, bool direct) {
    if (!valid(stamp)) return;
    if (!direct) {
      _routes.remove(key);
      return;
    }
    _routes[key] = _now() + 180000;
    if (_routes.length > 8) _routes.remove(_routes.keys.first);
  }

  HttpClient take(String? key) => key == null || privateMode
      ? HttpClient()
      : _clients.remove(key) ?? HttpClient();
  void release(int stamp, String? key, HttpClient client) {
    if (key == null || !valid(stamp)) {
      client.close(force: true);
      return;
    }
    _clients.remove(key)?.close(force: true);
    _clients[key] = client;
    if (_clients.length > 4)
      _clients.remove(_clients.keys.first)?.close(force: true);
  }
}
