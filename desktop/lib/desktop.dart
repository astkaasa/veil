import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:veil/main.dart' show notices;
import 'package:path_provider/path_provider.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:veil/catalog.dart';
import 'package:window_manager/window_manager.dart';

import 'video.dart';
import 'web_session.dart';

class SettingsStore {
  SettingsStore(this.file, {this.onFailure});
  final VoidCallback? onFailure;
  bool _failed = false;
  static const choices = {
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
    if (!{
      'prefs',
      'history',
      'queries',
      'watched',
      'bookmarks',
    }.contains(key)) {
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
          (e) => e.value is int && Uri.tryParse(e.key) != null,
        ),
        'prefs' =>
          choices.entries.every(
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

  final File file;
  final values = <String, dynamic>{};
  Future<void> _pending = Future.value();
  Future<void> get flushed => _pending;

  Future<void> read() async {
    if (!await file.exists()) return;
    final data = jsonDecode(await file.readAsString());
    if (data is! Map<String, dynamic>) throw const FormatException();
    final bad = data.keys.where((key) => !_valid(key, data[key])).toList();
    if (bad.isNotEmpty) {
      try {
        await file.copy(
          '${file.path}.invalid-${DateTime.now().millisecondsSinceEpoch}',
        );
      } on FileSystemException {
        onFailure?.call();
      }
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
    }
    values.addAll(data);
    if (bad.isNotEmpty) await _write();
  }

  Future<void> set(String key, Object value) {
    if (!_failed && values[key] == value) return _pending;
    values[key] = value;
    return _write();
  }

  Future<void> _write() {
    return _pending = _pending
        .then((_) async {
          final tmp = File('${file.path}.tmp');
          await tmp.writeAsString(jsonEncode(values), flush: true);
          await tmp.rename(file.path);
          _failed = false;
        })
        .catchError((Object e) {
          if (!_failed) onFailure?.call();
          _failed = true;
          debugPrint('Veil: unable to persist settings (${e.runtimeType})');
        });
  }
}

class DesktopPlatform extends VeilPlatform with WindowListener {
  DesktopPlatform(this.args);
  final List<String> args;
  final video = DesktopVideo();
  @override
  Future<List<int>> heights(String url) async => video.heights(url);
  @override
  Future<bool> chooseHeight(String url, int height) =>
      video.choose(url, height);
  late final SettingsStore store;
  late final WebSession web;
  Timer? _resize;

  // GTK can show and focus the window before Flutter's first lifecycle event.
  @override
  bool foreground = true;
  @override
  void onWindowFocus() => foreground = true;
  @override
  void onWindowBlur() => foreground = false;
  @override
  void onWindowMinimize() => foreground = false;
  @override
  bool get desktop => true;
  @override
  Future<Map<String, dynamic>> initialize() async {
    video.register();
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    store = SettingsStore(
      File('${dir.path}/settings.json'),
      onFailure: () {
        notices.currentState?.showSnackBar(
          const SnackBar(content: Text('设置保存失败，请检查磁盘空间与写入权限')),
        );
      },
    );
    try {
      await store.read();
    } on FormatException {
      await store.file.rename(
        '${store.file.path}.invalid-${DateTime.now().millisecondsSinceEpoch}',
      );
    }
    web = WebSession(
      dir,
      restored: [
        for (final i in [0, 1])
          if (store.values['browserSite$i'] == true ||
              store.values['visitedSite$i'] == true)
            i,
      ],
      visited: (i) => unawaited(store.set('visitedSite$i', true)),
      remember: (i) => unawaited(store.set('browserSite$i', true)),
    );
    await windowManager.ensureInitialized();
    await windowManager.waitUntilReadyToShow(
      const WindowOptions(title: 'Veil', minimumSize: Size(360, 420)),
    );
    final screens = await screenRetriever.getAllDisplays();
    final saved = store.values['bounds'];
    Rect? bounds;
    if (saved is List && saved.length == 4 && saved.every((v) => v is num)) {
      final v = saved.cast<num>().map((n) => n.toDouble()).toList();
      final rect = Rect.fromLTWH(v[0], v[1], v[2], v[3]);
      for (final screen in screens) {
        final area =
            (screen.visiblePosition ?? Offset.zero) &
            (screen.visibleSize ?? screen.size);
        if (rect.width >= 360 &&
            rect.height >= 420 &&
            area.contains(rect.topCenter + const Offset(0, 16)) &&
            rect.width <= area.width &&
            rect.height <= area.height) {
          bounds = rect;
        }
      }
    }
    if (bounds != null) {
      await windowManager.setBounds(bounds);
    } else {
      final size = (await screenRetriever.getPrimaryDisplay()).size;
      await windowManager.setSize(
        Size(
          (size.width * .84).clamp(360, 1280),
          (size.height * .82).clamp(420, 850),
        ),
      );
      await windowManager.center();
    }
    windowManager.addListener(this);
    await windowManager.setPreventClose(true);
    await windowManager.show();
    await windowManager.focus();
    final link = args
        .where((s) => siteOf(Uri.tryParse(s) ?? Uri()) >= 0)
        .firstOrNull;
    return {
      ...store.values,
      'cacheDir': (await getApplicationCacheDirectory()).path,
      'url': link,
    };
  }

  bool _closing = false;
  @override
  Future<void> onWindowClose() async {
    if (_closing) return;
    _closing = true;
    _resize?.cancel();
    // Unmount textures and persist progress while the engine is still alive.
    runApp(const SizedBox.shrink());
    await WidgetsBinding.instance.endOfFrame.timeout(
      const Duration(milliseconds: 500),
      onTimeout: () {},
    );
    web.dispose();
    await store.flushed;
    if (Platform.isLinux) {
      await const MethodChannel('veil/desktop').invokeMethod<void>('quit');
    } else {
      await windowManager.destroy();
    }
  }

  @override
  void onWindowMove() => _saveBounds();
  @override
  void onWindowResize() => _saveBounds();
  void _saveBounds() {
    _resize?.cancel();
    _resize = Timer(const Duration(milliseconds: 350), () async {
      if (await windowManager.isFullScreen() ||
          await windowManager.isMaximized() ||
          await windowManager.isMinimized()) {
        return;
      }
      final r = await windowManager.getBounds();
      if (r.width >= 360 && r.height >= 420) {
        await store.set('bounds', [r.left, r.top, r.width, r.height]);
      }
    });
  }

  @override
  Future<void> save(String name, Object value) =>
      store.set(name == 'store' ? 'bookmarks' : name, value);
  @override
  Future<void> clearSites() async {
    await web.clear();
    for (final site in [0, 1]) {
      await store.set('visitedSite$site', false);
      await store.set('browserSite$site', false);
    }
  }

  @override
  Stream<Duration> durations(String url) => video.durations(url);
  @override
  Future<void> fullscreen(bool enabled) => windowManager.setFullScreen(enabled);
  @override
  Future<String?> cookies(String url) async => null;
  @override
  Future<bool> verify(String url) async {
    if (web.busy) return false;
    if (!await web.open(url, player: false)) {
      await browser(url);
      return false;
    }
    return true;
  }

  @override
  Future<Map<String, String>?> sitePlayer(String url) async {
    if (web.busy) return null;
    if (!await web.open(url, player: true)) {
      await browser(url);
      return null;
    }
    return web.media;
  }

  @override
  Future<void> browser(String url) async {
    final uri = Uri.tryParse(url);
    if (uri != null && siteOf(uri) >= 0) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  @override
  Future<String?> bookmarks([String? export]) async {
    const types = [
      XTypeGroup(
        label: 'Veil JSON',
        extensions: ['json'],
        uniformTypeIdentifiers: ['public.json'],
      ),
    ];
    if (export != null) {
      final path = await getSaveLocation(
        suggestedName: 'Veil-bookmarks.json',
        acceptedTypeGroups: types,
      );
      if (path == null) return null;
      await File(path.path).writeAsString(export, flush: true);
      return 'ok';
    }
    final file = await openFile(acceptedTypeGroups: types);
    if (file == null) return null;
    if (await file.length() > 4 * 1024 * 1024) throw const FormatException();
    return file.readAsString();
  }
}
