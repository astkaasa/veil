import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// One mpv player per mounted video_player controller. This also serves the
/// short-lived preview player, without a second playback UI or decoder path.
class DesktopVideo extends VideoPlayerPlatform {
  DesktopVideo() : _attachTexture = true;
  DesktopVideo.headless() : _attachTexture = false;
  final bool _attachTexture;
  final _videos = <int, _Video>{};
  int _next = 0;

  void register() {
    MediaKit.ensureInitialized();
    VideoPlayerPlatform.instance = this;
  }

  @override
  Future<void> init() async {
    await Future.wait(_videos.keys.toList().map(dispose));
  }

  @override
  Future<int> create(DataSource dataSource) async {
    final id = ++_next;
    _videos[id] = _Video(dataSource, _attachTexture);
    return id;
  }

  Stream<Duration> durations(int playerId) async* {
    final player = _videos[playerId]?.player;
    if (player == null) return;
    yield player.state.duration;
    yield* player.stream.duration;
  }

  Future<bool> seekWithoutLength(int playerId, Duration to) async {
    final video = _videos[playerId];
    final native = video?.player.platform;
    if (video == null || native is! NativePlayer || to.isNegative) return false;
    try {
      if (await native.getProperty('seekable') != 'yes' ||
          video.closed ||
          video.player.state.duration > Duration.zero)
        return false;
      await video.player.seek(to);
      return !video.closed;
    } catch (_) {
      return false;
    }
  }

  List<int> heights(int playerId) =>
      _videos[playerId]?.tracks.keys.toList() ?? [];
  Future<bool> choose(int playerId, int height) async {
    final video = _videos[playerId];
    if (video == null) return false;
    final track = height == 0 ? VideoTrack.auto() : video.tracks[height];
    if (track == null) return false;
    try {
      await video.player.setVideoTrack(track);
      return !video.closed;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> dispose(int playerId) async =>
      _videos.remove(playerId)?.dispose();
  @override
  Stream<VideoEvent> videoEventsFor(int playerId) =>
      _videos[playerId]!.events.stream;
  @override
  Widget buildView(int playerId) => Video(
    key: ValueKey(playerId),
    controller: _videos[playerId]!.controller,
    controls: NoVideoControls,
    wakelock: false,
    pauseUponEnteringBackgroundMode: false,
    resumeUponEnteringForegroundMode: false,
  );

  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}
  @override
  Future<void> play(int playerId) async => _videos[playerId]?.player.play();
  @override
  Future<void> pause(int playerId) async => _videos[playerId]?.player.pause();
  @override
  Future<void> seekTo(int playerId, Duration position) async =>
      _videos[playerId]?.player.seek(position);

  @override
  Future<void> setLooping(int playerId, bool looping) async => _videos[playerId]
      ?.player
      .setPlaylistMode(looping ? PlaylistMode.single : PlaylistMode.none);
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async =>
      _videos[playerId]?.player.setRate(speed);
  @override
  Future<void> setVolume(int playerId, double volume) async =>
      _videos[playerId]?.player.setVolume(volume * 100);
  @override
  Future<Duration> getPosition(int playerId) async =>
      _videos[playerId]?.player.state.position ?? Duration.zero;
}

class _Video {
  final DataSource source;
  String get url => source.uri!;
  HttpClient? _probe;
  bool _failed = false;
  final Player player;
  late final VideoController controller;
  final events = StreamController<VideoEvent>();
  final _listeners = <StreamSubscription<dynamic>>[];
  bool ready = false, closed = false;

  Map<int, VideoTrack> get tracks => {
    for (final t in player.state.tracks.video)
      if ((t.h ?? 0) > 0 && t.image != true && t.albumart != true) t.h!: t,
  };

  _Video(this.source, bool attachTexture)
    : player = Player(
        configuration: PlayerConfiguration(
          protocolWhitelist: [
            'tcp', 'tls', 'http', 'https', 'crypto', 'data',
            // FFmpeg opens an HTTP tunnel for HLS subrequests behind a proxy.
            if (Platform.environment.keys.any(
              (k) =>
                  const {'https_proxy', 'http_proxy'}.contains(k.toLowerCase()),
            ))
              'httpproxy',
            if (source.uri!.startsWith('file:')) 'file',
          ],
        ),
      ) {
    if (attachTexture) {
      controller = VideoController(player);
      // Textures attach on the next frame, even on a stationary grid.
      WidgetsBinding.instance.scheduleFrame();
    }
    final stream = player.stream;
    _listeners.addAll([
      stream.duration.listen((_) => _initialize()),
      stream.videoParams.listen((_) => _initialize()),
      stream.playing.listen(
        (v) => _emit(
          VideoEvent(
            eventType: VideoEventType.isPlayingStateUpdate,
            isPlaying: v,
          ),
        ),
      ),
      stream.buffering.listen(
        (v) => _emit(
          VideoEvent(
            eventType: v
                ? VideoEventType.bufferingStart
                : VideoEventType.bufferingEnd,
          ),
        ),
      ),
      stream.buffer.listen(
        (v) => _emit(
          VideoEvent(
            eventType: VideoEventType.bufferingUpdate,
            buffered: [DurationRange(Duration.zero, v)],
          ),
        ),
      ),
      stream.completed.listen((v) {
        if (v) _emit(VideoEvent(eventType: VideoEventType.completed));
      }),
      stream.error.listen((message) {
        // mpv continues with video when the OS has no audio output.
        if (!message.endsWith('-> no sound.')) _error(message);
      }),
    ]);
    unawaited(_open());
  }

  Future<void> _open() async {
    try {
      final backend = player.platform;
      if (backend is NativePlayer) {
        // Keep accurate seeking, but skip rendering frames before the target.
        await backend.setProperty('hr-seek-framedrop', 'yes');
        if (closed) return;
      }
      await player.open(
        Media(url, httpHeaders: source.httpHeaders),
        play: false,
      );
      _initialize();
    } catch (_) {
      _error();
    }
  }

  void _initialize() {
    if (ready || closed || _failed) return;
    final state = player.state;
    final width = state.videoParams.dw ?? 0, height = state.videoParams.dh ?? 0;
    if (width <= 0 || height <= 0) return;
    // Movie subscribes to durations() for late VOD metadata. A playable
    // frame should never wait for the length of the entire playlist.
    ready = true;
    _emit(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: state.duration,
        size: Size(width.toDouble(), height.toDouble()),
      ),
    );
  }

  void _emit(VideoEvent event) {
    if (!closed && ready && !_failed) events.add(event);
  }

  // Some mpv builds only report a generic open failure. Only check the
  // original playlist on that path. Never follow redirects or copy credentials.
  Future<bool> _denied(Uri uri, HttpClient client) async {
    final request = await client.headUrl(uri);
    request.followRedirects = false;
    for (final entry in source.httpHeaders.entries) {
      if (const {
        'user-agent',
        'origin',
        'referer',
      }.contains(entry.key.toLowerCase())) {
        request.headers.set(entry.key, entry.value);
      }
    }
    final response = await request.close();
    return response.statusCode == 401 || response.statusCode == 403;
  }

  Future<void> _error([String message = '']) async {
    if (closed || _failed) return;
    _failed = true;
    var category =
        RegExp(
          r'\b(401|403)\b|forbidden',
          caseSensitive: false,
        ).hasMatch(message)
        ? 'access_denied'
        : RegExp(r'timeout|timed out', caseSensitive: false).hasMatch(message)
        ? 'timeout'
        : RegExp(
            r'network|connect|resolve host',
            caseSensitive: false,
          ).hasMatch(message)
        ? 'network'
        : RegExp(r'demux|decod|format', caseSensitive: false).hasMatch(message)
        ? 'demux'
        : 'video';
    final uri = Uri.parse(url);
    if (!ready &&
        category == 'video' &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.userInfo.isEmpty &&
        uri.path.toLowerCase().endsWith('.m3u8')) {
      try {
        final client = _probe = HttpClient();
        if (await _denied(
          uri,
          client,
        ).timeout(const Duration(milliseconds: 1500))) {
          category = 'access_denied';
        }
      } catch (_) {
        // Keep the original classification if the check could not finish.
      } finally {
        _probe?.close(force: true);
        _probe = null;
      }
    }
    if (!closed) {
      events.addError(PlatformException(code: 'video', message: category));
    }
  }

  Future<void> dispose() async {
    closed = true;
    _probe?.close(force: true);
    await Future.wait(_listeners.map((listener) => listener.cancel()));
    await player.dispose();
    await events.close();
  }
}
