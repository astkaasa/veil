import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import 'catalog.dart';

final prefs = <String, dynamic>{};
final watched = <String, dynamic>{};
final queries = <String, dynamic>{};
final settingsVersion = ValueNotifier(0);

// Android can report an expansion before Flutter has resumed. Both playback
// and the privacy gate should see one settled exit, never a transient stop.
final inPip = PipVisibility();

class PipVisibility extends ValueNotifier<bool> with WidgetsBindingObserver {
  PipVisibility() : super(false);
  Timer? _exitLimit;

  // Both consumers make the same decision after an exit. A missing onStop
  // can leave Flutter inactive (onPause), hidden or paused indefinitely.
  bool get exitedInBackground =>
      !value &&
      WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed;

  @override
  set value(bool visible) {
    final state = WidgetsBinding.instance.lifecycleState;
    if (!visible &&
        value &&
        (state == AppLifecycleState.inactive ||
            state == AppLifecycleState.hidden ||
            state == AppLifecycleState.paused)) {
      // Only a mode exit starts the grace period. Repeated callbacks must
      // not prolong it, and an actual PiP session has no time limit.
      if (_exitLimit != null) return;
      WidgetsBinding.instance.addObserver(this);
      _exitLimit = Timer(const Duration(seconds: 1), stopped);
      return;
    }
    _settle(visible);
  }

  // onStop is conclusive even when Flutter was already paused inside PiP.
  void stopped() => _settle(false);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed ||
        state == AppLifecycleState.detached) {
      stopped();
    }
  }

  void _settle(bool visible) {
    if (_exitLimit != null) {
      _exitLimit!.cancel();
      _exitLimit = null;
      WidgetsBinding.instance.removeObserver(this);
    }
    super.value = visible;
  }
}

final lockState = ValueNotifier(false);
bool get appLocked => lockState.value;
set appLocked(bool value) => lockState.value = value;
bool get privateMode => prefs['private'] == true;
bool get shieldEnabled =>
    prefs['lock'] == true || prefs['shield'] == true || privateMode;
int number(String k, int fallback) => prefs[k] as int? ?? fallback;
void persist(String name, Map data) {
  host.save(name, jsonEncode(data));
}

void change(String name, dynamic value) {
  prefs[name] = value;
  persist('prefs', prefs);
  settingsVersion.value++;
  if (!host.desktop && ['lock', 'shield', 'private'].contains(name)) {
    bridge.invokeMethod<void>('secure', shieldEnabled);
  }
}

String videoKey(String url) {
  final u = Uri.parse(url);
  if (siteOf(u) == 1) {
    final parts = missavParts(u);
    if (parts.length == 1 && !parts.single.contains('/')) {
      return 'missav/video/${parts.single.toLowerCase()}';
    }
    return url.split('?').first;
  }
  return u.queryParameters['viewkey'] ?? url.split('?').first;
}

// Prior versions used a full MissAV URL. Normalize in memory; the next
// ordinary write upgrades the stored map without writing in private mode.
void normalizePlayback(Map<String, int> progress) {
  final all = <String, dynamic>{};
  final positions = <String, int>{};
  for (final entry in progress.entries) {
    final k = entry.key;
    final key = k.startsWith('https://') ? videoKey(k) : k;
    positions[key] = entry.value;
  }
  for (final item in watched.values) {
    if (item is! Map ||
        item['url'] is! String ||
        item['title'] is! String ||
        item['date'] is! int ||
        item['pos'] is! int ||
        item['duration'] is! int) {
      continue;
    }
    final uri = Uri.tryParse(item['url']);
    if (uri == null || siteOf(uri) < 0) continue;
    final k = videoKey(item['url']);
    if (all.containsKey(k) && all[k]['date'] > item['date']) continue;
    all.remove(k);
    all[k] = item;
  }
  for (final e in all.entries) {
    if (completed(e.value)) {
      positions.remove(e.key);
    } else if (positions.containsKey(e.key) &&
        e.key.startsWith('missav/video/')) {
      positions[e.key] = e.value['pos'];
    }
  }
  watched
    ..clear()
    ..addAll(all);
  progress
    ..clear()
    ..addAll(positions);
}

Iterable<String> recent(int site) =>
    (queries['$site'] as List? ?? []).cast<String>();
void recordSearch(int site, String text) {
  if (privateMode || text.trim().isEmpty) return;
  queries['$site'] = {text.trim(), ...recent(site)}.take(30).toList();
  persist('queries', queries);
}

bool hasLength(Map m) => (m['duration'] as int) > 0;

double progressOf(Map m) => !hasLength(m)
    ? 0
    : ((m['pos'] as int) / (m['duration'] as int)).clamp(0, 1).toDouble();

bool completed(Map m) => m['completed'] is bool
    ? m['completed'] as bool
    : (m['duration'] as int) > 0 &&
          (m['duration'] as int) - (m['pos'] as int) <= 5000;
