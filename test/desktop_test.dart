import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil/adaptive.dart';
import 'package:veil/catalog.dart';
import 'package:veil/cache.dart';
import 'package:veil/main.dart';
import 'package:veil/navigation.dart';
import 'package:veil/player.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'player_test.dart' show FakeMedia;

class _SlowMedia extends FakeMedia {
  final gate = Completer<void>();
  @override
  Future<void> seekTo(int playerId, Duration position) async {
    await super.seekTo(playerId, position);
    await gate.future;
  }
}

class _Desktop extends AndroidPlatform {
  @override
  bool get desktop => true;
  @override
  bool foreground = true;
  @override
  Future<List<int>> heights(int playerId) async => [480, 720];
  @override
  Future<bool> chooseHeight(int playerId, int height) async => true;
  final modes = <bool>[];
  @override
  Future<void> fullscreen(bool enabled) async => modes.add(enabled);
  @override
  Future<void> save(String name, Object value) async {}
}

void main() {
  late FakeMedia media;
  late _Desktop desktop;
  setUp(() {
    catalogs.clear();
    host = desktop = _Desktop();
    VideoPlayerPlatform.instance = media = FakeMedia();
  });
  tearDown(() {
    host = AndroidPlatform();
    forwardHistory.clear();
  });

  test('wide Android keeps the user column count', () {
    expect(gridColumns(390, 1), 1);
    expect(gridColumns(640, 2), 3);
    expect(gridColumns(2600, 1), 8);
    host = AndroidPlatform();
    expect(gridColumns(1450, 2), 2);
    expect(gridColumns(1000, 1), 1);
  });
  testWidgets('switching window layouts preserves selection and loaded tabs', (
    t,
  ) async {
    var requests = 0;
    Future<Catalog> load(String url) async {
      requests++;
      return Catalog(url, 'Test')
        ..entries.add(TileData('${homes[0]}channels/demo', 'Channel'));
    }

    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    t.view.physicalSize = const Size(1280, 720);
    await t.pumpWidget(Veil(homes.first, loader: load));
    await t.pumpAndSettle();
    expect(find.byType(NavigationBar), findsNothing);
    await t.tap(find.text('收藏'));
    await t.pumpAndSettle();
    for (final width in [600.0, 540.0, 360.0, 1100.0]) {
      t.view.physicalSize = Size(width, 620);
      await t.pumpAndSettle();
      if (width < 600) {
        expect(
          t.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          4,
        );
      }
      expect(t.takeException(), isNull);
    }
    await t.tap(find.text('首页'));
    await t.pumpAndSettle();
    expect(requests, 1);
    expect(find.text('Channel'), findsOneWidget);
  });

  testWidgets('hover waits, plays one muted preview and releases on exit', (
    t,
  ) async {
    await t.pumpWidget(
      MaterialApp(
        home: Reader(
          homes.first,
          loader: (url) async => Catalog(url, 'test')
            ..entries.add(
              TileData(
                '${homes[0]}view_video.php?viewkey=abc',
                'Clip',
                clip: 'https://example.org/test.mp4',
              ),
            ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(
      t.getCenter(find.byTooltip('播放预览')) + const Offset(45, -10),
    );
    await t.pump(const Duration(milliseconds: 150));
    expect(media.requests, isEmpty);
    await t.pump(const Duration(milliseconds: 200));
    await t.pump();
    expect(media.plays, [1]);
    expect(media.volumes.last, 0);
    await mouse.moveTo(Offset.zero);
    await t.pump();
    expect(find.byType(ClipPreview), findsNothing);
    await t.runAsync(() => Future<void>.delayed(Duration.zero));
    await t.pump();
    expect(media.disposed, 1);
  });

  testWidgets('repeat coalesces pending seeks and clamps to duration', (
    t,
  ) async {
    final slow = _SlowMedia()..duration = const Duration(seconds: 27);
    VideoPlayerPlatform.instance = slow;
    final page = Catalog('${homes.first}view_video.php?viewkey=abc', 'Test')
      ..sources['720p'] = 'https://example.org/test.mp4';
    await t.pumpWidget(MaterialApp(home: Scaffold(body: Movie(page, {}))));
    await t.pump();
    await t.pump();
    const right = LogicalKeyboardKey.arrowRight;
    await t.sendKeyDownEvent(right);
    await t.sendKeyRepeatEvent(right);
    await t.pump();
    expect(find.textContaining('00:10'), findsWidgets);
    for (var i = 0; i < 2; i++) {
      await t.pump(const Duration(milliseconds: 125));
      await t.sendKeyRepeatEvent(right);
    }
    await t.sendKeyUpEvent(right);
    expect(slow.positions.single.inSeconds, 10);
    slow.gate.complete();
    await t.pump();
    expect(slow.positions.map((e) => e.inSeconds), [10, 27]);
    desktop.foreground = false;
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    expect(slow.positions.length, 2);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('playback keys and full screen belong to active player', (
    t,
  ) async {
    final page = Catalog('${homes.first}view_video.php?viewkey=abc', 'Test')
      ..sources['720p'] = 'https://example.org/test.mp4';
    await t.pumpWidget(MaterialApp(home: Scaffold(body: Movie(page, {}))));
    await t.pump();
    await t.pump();
    expect(media.plays, [1]);
    final player = t.state<MovieState>(find.byType(Movie));
    expect(player.qualityItems, ['自动', '720p', '480p']);
    await player.switchQuality('480p');
    await t.pump();
    expect(player.nativeChoice, '480p');
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    await t.pump();
    expect(
      t.state<MovieState>(find.byType(Movie)).video!.value.isPlaying,
      isFalse,
    );
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect(media.positions.last.inSeconds, 10);
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect(media.positions.last.inSeconds, 40);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    expect(media.positions.last.inSeconds, 10);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    expect(media.positions.last, Duration.zero);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
    await t.sendKeyRepeatEvent(LogicalKeyboardKey.arrowDown);
    expect(media.volumes.last, closeTo(0.95, .001));
    await t.pump(const Duration(milliseconds: 130));
    await t.sendKeyRepeatEvent(LogicalKeyboardKey.arrowDown);
    await t.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
    expect(media.volumes.last, closeTo(0.90, .001));
    await t.sendKeyEvent(LogicalKeyboardKey.keyF);
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(desktop.modes, [true, false]);
    await t.pumpWidget(const SizedBox());
  });
}
