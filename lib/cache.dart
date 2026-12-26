import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'catalog.dart';
import 'list_filters.dart';
import 'navigation.dart';
import 'prefs.dart';
import 'startup.dart';

/// Cache only the first response, never the mutable list used for pagination.
class CatalogCache {
  final _entries = <String, (DateTime, Catalog)>{};
  final _pending = <String, Future<Catalog>>{};
  final Duration ttl;
  final int capacity;
  CatalogCache({this.ttl = const Duration(minutes: 15), this.capacity = 32});
  Directory? folder;
  int generation = 0;
  Future<void> _io = Future.value();
  Future<void> flush() => _io;
  final persistent = <String>{};
  File _file(String url) =>
      File('${folder!.path}/${sha256.convert(utf8.encode(url))}.json');
  Future<Catalog?> _read(String url) async {
    if (folder == null || !persistent.contains(url)) return null;
    await _io;
    try {
      final f = _file(url);
      if (!await f.exists()) return null;
      if (DateTime.now().difference(await f.lastModified()).inHours >= 24) {
        await f.delete();
        return null;
      }
      final data = jsonDecode(await f.readAsString()) as Map;
      if (data['schema'] != 2) return null;
      final page = Catalog(data['url'], data['title'])
        ..fetched = DateTime.fromMillisecondsSinceEpoch(data['time'])
        ..next = data['next']
        ..moreVideos = data['moreVideos']
        ..filters.addAll(Map<String, String>.from(data['filters']))
        ..profiles.addAll(Map<String, String>.from(data['profiles']));
      for (final row in data['items']) {
        page.entries.add(
          TileData(
            row[0],
            row[1],
            cover: row[2],
            clip: row[3],
            listUrl: page.url,
            time: row[4],
            author: row[5],
            profile: row[6],
          ),
        );
      }
      return page;
    } catch (_) {
      return null;
    }
  }

  void _store(String url, Catalog p) {
    if (folder == null || !persistent.contains(url)) return;
    final f = _file(url);
    _io = _io.then((_) async {
      try {
        if (!p.persist || p.video || p.verify || p.entries.isEmpty) {
          if (await f.exists()) await f.delete();
          return;
        }
        await f.parent.create(recursive: true);
        final tmp = File('${f.path}.tmp');
        await tmp.writeAsString(
          jsonEncode({
            'schema': 2,
            'moreVideos': p.moreVideos,
            'url': p.url,
            'title': p.title,
            'time': p.fetched.millisecondsSinceEpoch,
            'next': p.next,
            'filters': p.filters,
            'profiles': p.profiles,
            'items': [
              for (final t in p.entries)
                [t.url, t.title, t.cover, t.clip, t.time, t.author, t.profile],
            ],
          }),
        );
        await tmp.rename(f.path);
      } on FileSystemException {
        /* Disk cache is optional. */
      }
    });
  }

  void resetMemory() {
    startupMemory.clear();
    generation++;
    _pending.clear();
    _entries.clear();
  }

  void clear() {
    startupMemory.clear();
    generation++;
    final d = folder;
    if (d != null) {
      _io = _io.then((_) async {
        try {
          if (await d.exists()) await d.delete(recursive: true);
        } on FileSystemException {
          /* Evicted. */
        }
      });
    }
    _entries.clear();
    _pending.clear();
  }

  Catalog _copy(Catalog data) => Catalog(data.url, data.title)
    ..fetched = data.fetched
    ..filters.addAll(data.filters)
    ..profiles.addAll(data.profiles)
    ..entries.addAll(data.entries)
    ..next = data.next
    ..moreVideos = data.moreVideos
    ..poster = data.poster;
  Future<Catalog> get(
    String url,
    Future<Catalog> Function(String) loader, {
    bool refresh = false,
  }) async {
    if (privateMode) return loader(url);
    final cached = _entries.remove(url);
    if (cached != null && DateTime.now().difference(cached.$1) < ttl) {
      _entries[url] = cached;
      if (!refresh) return _copy(cached.$2);
    }
    if (refresh) _pending.remove(url);
    bool fromDisk = false;
    final future = _pending.putIfAbsent(url, () async {
      if (!refresh && folder != null && persistent.contains(url)) {
        final disk = await _read(url);
        if (disk != null) {
          fromDisk = true;
          return disk;
        }
      }
      return loader(url);
    });
    try {
      final page = await future;
      final current = _pending[url] == future;
      if (page.verify || page.video || !page.persist) {
        if (current) {
          _entries.remove(url);
          _store(url, page);
        }
        return page;
      }
      if (page.entries.isEmpty || !keepsListSelection(url, page.url)) {
        return page;
      }
      if (current) {
        if (!fromDisk) _store(url, page);
        _entries[url] = (page.fetched, page);
        if (_entries.length > capacity) _entries.remove(_entries.keys.first);
      }
      return _copy(page);
    } finally {
      if (_pending[url] == future) _pending.remove(url);
    }
  }
}

final catalogs = CatalogCache();

class Covers {
  static Directory? dir;
  static int generation = 0;
  static final client = HttpClient()
    ..maxConnectionsPerHost = 4
    ..connectionTimeout = const Duration(seconds: 10);
  static final pending = <(String, bool), Future<Uint8List>>{};
  static void resetMemory() {
    generation++;
    pending.clear();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }

  static Future<void> clear() async {
    resetMemory();
    try {
      if (await dir?.exists() == true) await dir!.delete(recursive: true);
    } on FileSystemException {
      /* Evicted by Android. */
    }
  }

  static Future<void> prune() async {
    try {
      final folder = dir;
      if (folder == null || !await folder.exists()) return;
      final files = <(File, FileStat)>[];
      await for (final f in folder.list(followLinks: false)) {
        if (f is File &&
            f.path.endsWith('.tmp') &&
            DateTime.now().difference(await f.lastModified()).inHours >= 1) {
          await f.delete();
        }
        if (f is File && f.path.endsWith('.img')) {
          files.add((f, await f.stat()));
        }
      }
      files.sort((a, b) => b.$2.modified.compareTo(a.$2.modified));
      var total = 0;
      for (final (file, stat) in files) {
        total += stat.size;
        if (total > number("covers", 256) * 1024 * 1024 ||
            DateTime.now().difference(stat.modified).inHours >= 24) {
          await file.delete();
        }
      }
    } on FileSystemException {
      /* Android can evict cached files concurrently. */
    }
  }

  static Future<Uint8List> load(String url, String page) {
    final token = generation;
    final id = (url, privateMode);
    return pending.putIfAbsent(
      id,
      () => _read(url, page, token).whenComplete(() {
        if (generation == token) pending.remove(id);
      }),
    );
  }

  static int writes = 0;
  static Future<Uint8List> _read(String url, String page, int token) async {
    final folder = privateMode ? null : dir;
    final key = sha256.convert(utf8.encode(url));
    final f = File('${folder?.path}/$key.img');
    try {
      if (folder != null &&
          await f.exists() &&
          DateTime.now().difference(await f.lastModified()).inHours < 24) {
        final bytes = await f.readAsBytes();
        if (bytes.isNotEmpty && bytes.length <= 4 * 1024 * 1024) return bytes;
        await f.delete();
      }
    } on FileSystemException {
      /* Treat as cache miss. */
    }
    if (token != generation) throw const HttpException('已取消');
    final request = await client.getUrl(Uri.parse(url));
    mediaHeaders(page, url).forEach(request.headers.set);
    final response = await request.close().timeout(const Duration(seconds: 15));
    if (response.statusCode != 200 ||
        response.contentLength > 4 * 1024 * 1024 ||
        !(response.headers.contentType?.mimeType.startsWith('image/') ??
            false)) {
      await response.listen(null).cancel();
      throw const HttpException('封面不可用');
    }
    final data = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(const Duration(seconds: 10))) {
      data.add(chunk);
      if (data.length > 4 * 1024 * 1024) throw const FormatException();
    }
    final bytes = data.takeBytes();
    final policy = response.headers['cache-control']?.join(',') ?? '';
    if (token == generation &&
        folder != null &&
        !RegExp(
          'no-store|no-cache|private|max-age=0',
          caseSensitive: false,
        ).hasMatch(policy)) {
      try {
        await folder.create(recursive: true);
        final tmp = File('${f.path}.$token.tmp');
        await tmp.writeAsBytes(bytes);
        if (token == generation) {
          await tmp.rename(f.path);
        } else {
          await tmp.delete();
        }
        if (++writes % 16 == 0) prune();
      } on FileSystemException {
        /* Keep displaying the downloaded cover. */
      }
    }
    return bytes;
  }
}

// Use a stable image key instead of allocating a different MemoryImage for
// every disk read. ResizeImage adds the decode size to this cache identity.
typedef _CoverKey = (String, int, bool);

class _CoverProvider extends ImageProvider<_CoverKey> {
  _CoverProvider(this.url, this.page)
    : key = (url, Covers.generation, privateMode);
  final _CoverKey key;
  final String url, page;
  @override
  Future<_CoverKey> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(key);
  @override
  ImageStreamCompleter loadImage(_CoverKey key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(codec: _decode(decode), scale: 1);
  Future<ui.Codec> _decode(ImageDecoderCallback decode) async {
    if (key.$2 != Covers.generation || key.$3 != privateMode) {
      throw const HttpException('已取消');
    }
    final data = await Covers.load(url, page);
    try {
      return await decode(await ui.ImmutableBuffer.fromUint8List(data));
    } catch (_) {
      final dir = Covers.dir;
      if (dir != null && !privateMode && key.$2 == Covers.generation) {
        try {
          await File(
            '${dir.path}/${sha256.convert(utf8.encode(url))}.img',
          ).delete();
        } on FileSystemException {
          /* Already evicted. */
        }
      }
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) => other is _CoverProvider && other.key == key;
  @override
  int get hashCode => key.hashCode;
}

int coverWidth(double logicalWidth, double pixelRatio) =>
    ((logicalWidth * pixelRatio / 64).ceil() * 64).clamp(128, 960);

class Cover extends StatelessWidget {
  const Cover(this.url, this.page, {super.key});
  final String url, page;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final width = coverWidth(
        box.maxWidth,
        MediaQuery.devicePixelRatioOf(context),
      );
      return Image(
        image: ResizeImage(
          _CoverProvider(url, page),
          width: width,
          height: width * 2,
          policy: ResizeImagePolicy.fit,
        ),
        fit: BoxFit.cover,
        excludeFromSemantics: true,
        errorBuilder: (_, _, _) => const SizedBox.shrink(),
      );
    },
  );
}

/// Only short, cacheable, progressive preview files belong here.
class PreviewFiles {
  static Directory? dir;
  static int generation = 0;
  static const maxFile = 12 * 1024 * 1024;
  static Future<void> clear() async {
    generation++;
    try {
      if (await dir?.exists() == true) await dir!.delete(recursive: true);
    } on FileSystemException {
      /* Evicted. */
    }
  }

  static Future<void> prune() async {
    final folder = dir;
    if (folder == null) return;
    try {
      if (!await folder.exists()) return;
      final files = <(File, FileStat)>[];
      await for (final f in folder.list(followLinks: false)) {
        if (f is File) files.add((f, await f.stat()));
      }
      files.sort((a, b) => b.$2.modified.compareTo(a.$2.modified));
      int total = 0;
      for (final (file, stat) in files) {
        final age = DateTime.now().difference(stat.modified);
        if (file.path.endsWith('.tmp')) {
          if (age.inHours >= 1) await file.delete();
          continue;
        }
        total += stat.size;
        if (total > number("clips", 96) * 1024 * 1024 || age.inHours >= 24) {
          await file.delete();
        }
      }
    } on FileSystemException {
      /* Android may evict files. */
    }
  }

  static File file(String url) {
    final ext = Uri.parse(url).path.toLowerCase().endsWith('.webm')
        ? 'webm'
        : 'mp4';
    return File('${dir!.path}/${sha256.convert(utf8.encode(url))}.$ext');
  }

  static Future<File?> load(
    String url,
    String page,
    HttpClient client, {
    bool cacheOnly = false,
  }) async {
    final token = generation;
    final uri = Uri.parse(url);
    if (privateMode ||
        dir == null ||
        uri.scheme != 'https' ||
        !RegExp(r'\.(mp4|webm)$', caseSensitive: false).hasMatch(uri.path)) {
      return null;
    }
    final dest = file(url);
    File? tmp;
    try {
      if (await dest.exists() &&
          DateTime.now().difference(await dest.lastModified()).inHours < 24 &&
          await dest.length() > 0) {
        return token == generation && !privateMode ? dest : null;
      }
      if (cacheOnly || token != generation || privateMode) return null;
      final req = await client.getUrl(uri);
      mediaHeaders(page, url).forEach(req.headers.set);
      final res = await req.close();
      if (res.statusCode != 200 ||
          res.contentLength <= 0 ||
          res.contentLength > maxFile ||
          !(res.headers.contentType?.mimeType.startsWith('video/') ?? false) ||
          RegExp(
            r'no-store|no-cache|private|max-age=0',
            caseSensitive: false,
          ).hasMatch(res.headers['cache-control']?.join(',') ?? '')) {
        await res.listen(null).cancel();
        return null;
      }
      await dest.parent.create(recursive: true);
      tmp = File('${dest.path}.${DateTime.now().microsecondsSinceEpoch}.tmp');
      await res.pipe(tmp.openWrite());
      if (token != generation ||
          privateMode ||
          await tmp.length() != res.contentLength) {
        return null;
      }
      await tmp.rename(dest.path);
      tmp = null;
      prune();
      return dest;
    } on IOException {
      return null;
    } finally {
      if (tmp != null) {
        try {
          await tmp.delete();
        } on FileSystemException {
          /* Removed. */
        }
      }
    }
  }
}

void setPrivateMode(bool enabled) {
  if (enabled == privateMode) return;
  forwardHistory.clear();
  catalogs.resetMemory();
  Covers.resetMemory();
  PreviewFiles.generation++;
  change('private', enabled);
}
