import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil/cache.dart';
import 'package:veil/catalog.dart';

void main() {
  test('deduplicates requests and preserves pristine first pages', () async {
    final cache = CatalogCache(capacity: 1);
    int count = 0;
    Future<Catalog> fetch(String url) async {
      count++;
      return Catalog(url, 'list')..entries.add(const TileData('id', 'sample'));
    }

    final pages = await Future.wait([
      cache.get('a', fetch),
      cache.get('a', fetch),
    ]);
    pages.first.entries.clear();
    expect(pages.last.entries.length, 1);
    expect((await cache.get('a', fetch)).entries.length, 1);
    expect(count, 1);
    await cache.get('a', fetch, refresh: true);
    await cache.get('b', fetch);
    await cache.get('a', fetch);
    expect(count, 4);
    cache.clear();
    await cache.get('a', fetch);
    expect(count, 5);
  });
  test('never reuse playback, empty or verification pages', () async {
    final cache = CatalogCache();
    int count = 0;
    Future<Catalog> fetch(String url) async {
      count++;
      final p = Catalog(url, 'test');
      if (url != 'empty') p.entries.add(const TileData('id', 'test'));
      p.verify = url == 'verify';
      p.video = url == 'video';
      return p;
    }

    for (final url in ['verify', 'video', 'empty']) {
      await cache.get(url, fetch);
      await cache.get(url, fetch);
    }
    expect(count, 6);
  });
  test('bounded disk cache expires and clears only cover files', () async {
    final folder = await Directory.systemTemp.createTemp('veil-test');
    Covers.dir = folder;
    final old = await File('${folder.path}/old.img').writeAsString('old');
    await old.setLastModified(DateTime.now().subtract(const Duration(days: 2)));
    final fresh = await File('${folder.path}/fresh.img').writeAsString('fresh');
    await Covers.prune();
    expect(old.existsSync(), false);
    expect(fresh.existsSync(), true);
    await folder.delete(recursive: true);
    Covers.dir = null;
  });
  test('source origin is sent without query parameters to media hosts', () {
    expect(
      mediaHeaders(
        'https://www.pornhub.com/video/search?search=test',
        'https://cdn.example.com/clip.webm',
      ),
      containsPair('Referer', 'https://www.pornhub.com/'),
    );
    expect(
      mediaHeaders('https://example.org/', 'https://example.com'),
      isEmpty,
    );
  });
  test('standard MissAV sources and dynamic player fallback', () {
    for (final source in [
      '<video id="player"><source data-src="https://example.com/media.m3u8"></video>',
      """<script>const source = 'https://example.com/media.m3u8';</script>""",
    ]) {
      final p = decodePage(('https://missav.ws/cn/v-123', source));
      expect(p.sources.values.single, 'https://example.com/media.m3u8');
    }
    final p = decodePage((
      'https://missav.ws/cn/v-123',
      '<div id="player"></div>',
    ));
    expect(p.video, true);
    expect(p.sources, isEmpty);
  });
}
