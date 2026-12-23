import 'catalog.dart';

typedef PreviewSource = ({String url, String page, bool sample});

bool phClipExpired(String clip) {
  final uri = Uri.tryParse(clip);
  if (uri == null || !uri.host.endsWith('.phncdn.com')) return false;
  final query = uri.queryParameters;
  final expiry = int.tryParse(
    query['validto'] ??
        RegExp(r'(?:^|~)exp=(\d+)').firstMatch(query['hdnea'] ?? '')?[1] ??
        '',
  );
  return expiry != null &&
      expiry <= DateTime.now().millisecondsSinceEpoch ~/ 1000;
}

/// Per reader. A page of signed URLs typically expires together. Share one
/// request without replacing the visible list or losing pagination.
class PreviewLinks {
  PreviewLinks(this.load);
  final Future<Catalog> Function(String) load;
  final _pages = <String, (DateTime, Future<Map<String, String>?>)>{};

  Future<Map<String, String>?> _read(String page) async {
    try {
      final fresh = await load(page).timeout(const Duration(seconds: 8));
      if (fresh.verify || siteOf(Uri.parse(fresh.url)) != 0) return null;
      return {
        for (final item in fresh.entries)
          if (item.clip.isNotEmpty && !phClipExpired(item.clip))
            if (phVideoId(item.url) case final id?) id: item.clip,
      };
    } catch (_) {
      return null;
    }
  }

  Future<PreviewSource?> recover(
    TileData item,
    String page, {
    required bool manual,
    required bool Function() active,
  }) async {
    if (item.clip.isNotEmpty) {
      final uri = Uri.parse(item.clip);
      if (siteOf(uri) != 0 && !uri.host.endsWith('.phncdn.com')) return null;
    }
    final id = phVideoId(item.url);
    if (id == null || siteOf(Uri.parse(page)) != 0 || !active()) return null;
    final now = DateTime.now();
    _pages.removeWhere((_, entry) => !entry.$1.isAfter(now));
    final entry = _pages.putIfAbsent(
      page,
      () => (now.add(const Duration(minutes: 1)), _read(page)),
    );
    final clips = await entry.$2;
    if (clips == null || !active()) return null;
    final clip = clips[id];
    if (clip != null && clip != item.clip && !phClipExpired(clip)) {
      return (url: clip, page: page, sample: false);
    }

    // Only a deliberate tap may stream a few seconds of the same video's
    // low-quality rendition. Never open a detail page for grid autoplay.
    if (!manual) return null;
    final detail = await load(item.url).timeout(const Duration(seconds: 8));
    if (!active() ||
        detail.verify ||
        !detail.video ||
        phVideoId(detail.url) != id) {
      return null;
    }
    for (final key in const ['240p', '360p', '480p', '默认']) {
      final url = detail.sources[key];
      if (url == null || phClipExpired(url)) continue;
      final uri = Uri.tryParse(url);
      if (uri != null &&
          uri.scheme == 'https' &&
          RegExp(
            r'\.(m3u8|mp4|webm)$',
            caseSensitive: false,
          ).hasMatch(uri.path)) {
        return (url: url, page: detail.url, sample: true);
      }
    }
    return null;
  }
}
