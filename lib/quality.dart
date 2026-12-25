import 'package:flutter/services.dart';

import 'catalog.dart';

export 'platform.dart' show tracks;

final qualityPrefs = <int, String>{};
int? heightOf(String? q) => q != null && RegExp(r'^\d+p$').hasMatch(q)
    ? int.tryParse(q.substring(0, q.length - 1))
    : null;
List<String> sortedChoices(Iterable<String> choices) {
  final out = choices.toSet().toList();
  int weight(String v) => v == '自动' ? 100000 : heightOf(v) ?? -1;
  return out..sort((a, b) => weight(b).compareTo(weight(a)));
}

String preferredChoice(Iterable<String> choices, String? preference) {
  if (choices.contains(preference)) return preference!;
  final target = heightOf(preference);
  final fixed = sortedChoices(choices).where((q) => heightOf(q) != null);
  if (target != null && fixed.isNotEmpty) {
    return fixed.where((q) => heightOf(q)! <= target).firstOrNull ?? fixed.last;
  }
  if (preference == '自动' && choices.contains('默认')) return '默认';
  if (choices.contains('720p')) return '720p';
  if (choices.contains('自动')) return '自动';
  return choices.first;
}

Future<void> saveQuality(int site, String value) async {
  final q = value == '默认' ? '自动' : value;
  qualityPrefs[site] = q;
  try {
    await host.save('quality$site', q);
  } on PlatformException {
    // Continue using the in-memory preference.
  } on MissingPluginException {
    return;
  }
}

Future<List<String>> trackChoices(int? playerId) async {
  if (playerId == null) return [];
  try {
    final heights = await host
        .heights(playerId)
        .timeout(const Duration(seconds: 2), onTimeout: () => const <int>[]);
    return sortedChoices(heights.where((h) => h > 0).map((h) => '${h}p'));
  } on PlatformException {
    return [];
  } on MissingPluginException {
    return [];
  }
}

Future<bool> selectTrack(int? playerId, String choice) async {
  if (playerId == null) return false;
  try {
    return await host
        .chooseHeight(playerId, heightOf(choice) ?? 0)
        .timeout(const Duration(seconds: 2), onTimeout: () => false);
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}
