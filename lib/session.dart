import 'dart:convert';
import 'dart:io';

import 'package:flutter/painting.dart';

import 'cache.dart';
import 'catalog.dart';
import 'library.dart';
import 'prefs.dart';
import 'quality.dart';

final saved = <Bookmark>[];
final history = <String, int>{};
bool autoplay = true;
int columns = 2;

void restoreSession(Map<String, dynamic> data) {
  for (final pair in {
    'prefs': prefs,
    'watched': watched,
    'queries': queries,
  }.entries) {
    pair.value.addAll(
      Map<String, dynamic>.from(jsonDecode(data[pair.key] ?? '{}')),
    );
  }
  for (int i = 0; i < 2; i++) {
    final q = data['quality$i'];
    if (q is String) qualityPrefs[i] = q;
  }
  columns = data['columns'] == 1 ? 1 : 2;
  PaintingBinding.instance.imageCache.maximumSizeBytes = 48 * 1024 * 1024;
  if (data['cacheDir'] != null) {
    catalogs.persistent.addAll([
      for (int n = 0; n < 8; n++) tabUrl(n ~/ 4, n % 4),
    ]);
    catalogs.folder = Directory("${data['cacheDir']}/lists");
    PreviewFiles.dir = Directory("${data['cacheDir']}/previews");
    PreviewFiles.prune();
    Covers.dir = Directory("${data['cacheDir']}/covers");
    Covers.prune();
  }
  saved.addAll(Bookmark.read(data['bookmarks'] ?? '[]'));
  history.addAll(Map<String, int>.from(jsonDecode(data['history'] ?? '{}')));
  normalizePlayback(history);
  autoplay = data['preview'] ?? true;
}
