import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'player_snapshot.dart';
import 'settings_recovery.dart';

const tracks = MethodChannel('veil/tracks');
const bridge = MethodChannel('veil/browser');
VeilPlatform host = AndroidPlatform();

/// Only the shell knows how preferences, web sessions and windows are hosted.
abstract class VeilPlatform {
  bool get desktop;
  bool get foreground =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  Future<Map<String, dynamic>> initialize();
  Future<void> save(String name, Object value);
  Future<void> clearSites() async {}
  Stream<Duration> durations(int playerId) => const Stream.empty();
  Future<bool> seekWithoutLength(int playerId, Duration to) async => false;
  Future<List<int>> heights(int playerId);
  Future<bool> chooseHeight(int playerId, int height);
  Future<String?> cookies(String url);
  bool mediaSession(int site) => false;
  Future<String?> mediaCookies(Uri url) async => null;
  String? userAgent(String url) => null;
  Future<bool> verify(String url);
  Future<void> browser(String url);
  Future<String?> bookmarks([String? export]);
  Future<Map<String, String>?> sitePlayer(String url);
  Future<Map<String, String>?> resolve(String url) async => null;
  void cancel(String url) {}
  Future<void> fullscreen(bool enabled) async {}
}

class AndroidPlatform extends VeilPlatform {
  @override
  bool get desktop => false;
  @override
  Future<Map<String, dynamic>> initialize() async {
    final data = Map<String, dynamic>.of(
      await bridge.invokeMapMethod<String, dynamic>('init', playerSnapshot) ??
          {},
    );
    repairSettings(data);
    return data;
  }

  @override
  Future<void> clearSites() => bridge.invokeMethod<void>('clearSites');
  @override
  bool mediaSession(int site) => Platform.isAndroid;
  @override
  Future<String?> mediaCookies(Uri url) =>
      bridge.invokeMethod<String>('mediaCookies', url.toString());
  @override
  Stream<Duration> durations(int playerId) {
    // Probe early for TIME_UNSET, then back off. A known duration may still
    // change on a growing playlist. Cancel the timer with the controller.
    late StreamController<Duration> stream;
    Timer? timer;
    int reads = 0, previous = 0;
    void schedule() {
      final delay = previous > 0
          ? 15000
          : reads < 5
          ? 200
          : reads < 24
          ? 1000
          : 5000;
      timer = Timer(Duration(milliseconds: delay), () async {
        reads++;
        try {
          final ms = await tracks.invokeMethod<int>('duration', {
            'playerId': playerId,
          });
          if (!stream.hasListener) return;
          if (ms != null && ms > 0 && previous != ms) {
            previous = ms;
            stream.add(Duration(milliseconds: ms));
          }
        } on MissingPluginException {
          unawaited(stream.close());
          return;
        } on PlatformException {
          // Retry transient failures while the player is alive.
        }
        if (stream.hasListener) schedule();
      });
    }

    stream = StreamController(
      onListen: schedule,
      onCancel: () => timer?.cancel(),
    );
    return stream.stream;
  }

  @override
  Future<bool> seekWithoutLength(int playerId, Duration to) async {
    try {
      return await tracks.invokeMethod<bool>('seek', {
            'playerId': playerId,
            'position': to.inMilliseconds,
          }) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<void> save(String name, Object value) =>
      bridge.invokeMethod<void>(name, value);
  @override
  Future<List<int>> heights(int playerId) async =>
      await tracks.invokeListMethod<int>('list', {'playerId': playerId}) ??
      const <int>[];
  @override
  Future<bool> chooseHeight(int playerId, int height) async =>
      await tracks.invokeMethod<bool>('select', {
        'playerId': playerId,
        'height': height,
      }) ??
      false;
  @override
  Future<String?> cookies(String url) =>
      bridge.invokeMethod<String>('cookies', url);
  @override
  Future<bool> verify(String url) async =>
      await bridge.invokeMethod<bool>('session', url) ?? false;
  @override
  Future<void> browser(String url) => bridge.invokeMethod<void>('browser', url);
  @override
  Future<String?> bookmarks([String? export]) =>
      bridge.invokeMethod<String>(export == null ? 'import' : 'export', export);
  @override
  Future<Map<String, String>?> sitePlayer(String url) =>
      bridge.invokeMapMethod<String, String>('sitePlayer', url);
  @override
  Future<Map<String, String>?> resolve(String url) =>
      bridge.invokeMapMethod<String, String>('resolve', url);
  @override
  void cancel(String url) {
    bridge.invokeMethod<void>('cancelResolve', url);
  }
}
