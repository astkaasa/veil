import 'dart:convert';

const _choices = {
  'theme': [0, 1, 2, 3],
  'density': [0, 1, 2],
  'volume': [0, 10, 25, 50, 75, 100],
  'length': [0, 5, 10, 15, 30],
  'covers': [64, 128, 256, 512, 1024],
  'clips': [32, 64, 96, 128, 256, 512],
};

bool _valid(String key, Object? value) {
  if (key == 'site') return value is int && (value == 0 || value == 1);
  if (key == 'preview') return value is bool;
  if (!{'prefs', 'history', 'queries', 'watched', 'bookmarks'}.contains(key)) {
    return true;
  }
  if (value is! String) return false;
  try {
    final data = jsonDecode(value);
    if (key == 'bookmarks') return data is List;
    if (data is! Map<String, dynamic>) return false;
    return switch (key) {
      'queries' => data.values.every(
        (v) => v is List && v.every((q) => q is String),
      ),
      'history' => data.entries.every(
        (e) =>
            e.value is int &&
            (!e.key.startsWith('https://') || Uri.tryParse(e.key) != null),
      ),
      'prefs' =>
        _choices.entries.every(
              (e) =>
                  !data.containsKey(e.key) ||
                  (data[e.key] is int && e.value.contains(data[e.key])),
            ) &&
            (!data.containsKey('color') || data['color'] is int),
      _ => true,
    };
  } on FormatException {
    return false;
  }
}

/// Validate each stored section independently, retaining usable entries.
bool repairSettings(Map<String, dynamic> data) {
  final bad = data.keys.where((key) => !_valid(key, data[key])).toList();
  for (final key in bad) {
    final old = data.remove(key);
    if (old is! String) continue;
    try {
      final entries = jsonDecode(old);
      if (entries is! Map<String, dynamic>) continue;
      entries.removeWhere((k, v) => !_valid(key, jsonEncode({k: v})));
      if (entries.isNotEmpty) data[key] = jsonEncode(entries);
    } on FormatException {
      // Only the damaged section is discarded.
    }
  }
  return bad.isNotEmpty;
}
