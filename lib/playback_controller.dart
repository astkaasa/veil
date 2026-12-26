import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:video_player/video_player.dart' show VideoPlayerValue;
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'catalog.dart';
import 'media_session.dart';
import 'startup.dart';
import 'playback_seeks.dart';

// A public MissAV playlist may work with the platform HTTP stack. Never
// forward session or arbitrary caller headers to a decoder following redirects.
bool anonymousCdnSource(DataSource source) {
  final uri = Uri.parse(source.uri!);
  final page = Uri.tryParse(source.httpHeaders['Referer'] ?? '');
  return mediaDestination(1, uri) &&
      siteOf(uri) == -1 &&
      uri.path.toLowerCase().endsWith('.m3u8') &&
      page != null &&
      siteOf(page) == 1 &&
      page.toString() == '${page.origin}/' &&
      source.httpHeaders['Origin'] == page.origin &&
      source.httpHeaders.keys.every(
        const {'User-Agent', 'Referer', 'Origin'}.contains,
      );
}

enum PlaybackPhase { creating, ready, failed, disposed }

/// One native handle per controller. A controller is never reused after failure.
/// Position comes only from getPosition, completion only from the native event.
class PlaybackController extends ValueNotifier<VideoPlayerValue> {
  PlaybackController(
    Uri url, {
    Map<String, String> httpHeaders = const {},
    VideoFormat? formatHint,
    bool mixWithOthers = false,
    bool direct = false,
    StartupAttempt? timing,
    bool learn = false,
  }) : this._(
         DataSource(
           sourceType: DataSourceType.network,
           uri: url.toString(),
           httpHeaders: httpHeaders,
           formatHint: formatHint,
         ),
         mixWithOthers,
         direct,
         timing,
         learn,
       );
  PlaybackController.file(File file, {bool mixWithOthers = false})
    : this._(
        DataSource(
          sourceType: DataSourceType.file,
          uri: file.absolute.uri.toString(),
        ),
        mixWithOthers,
        false,
        null,
        false,
      );
  PlaybackController._(
    this._source,
    this._mix,
    this._direct,
    this.timing,
    this._learn,
  ) : super(const VideoPlayerValue(duration: Duration.zero));

  final DataSource _source;
  MediaSession? _session;
  final bool _mix, _direct, _learn;
  final StartupAttempt? timing;
  int get _stamp => timing?.trace.epoch ?? startupMemory.epoch;
  bool _preferred = false;
  bool get usedPreferred => _preferred;
  String get _key =>
      "${_source.httpHeaders['Origin']}|${Uri.parse(dataSource).origin}";
  void _recordRoute(bool direct) {
    if (timing != null && anonymousCdnSource(_source))
      startupMemory.route(_stamp, _key, direct);
  }

  void Function()? onProgress;
  // Installed at the handoff from initialization to interactive controls.
  // The first real progress sample permanently ends recovery for this handle.
  void Function(Object error, bool requested)? onStartupFailure;
  Future<void> _readFrame(int id) async {
    try {
      final value = await tracks.invokeMethod<int>('firstFrame', {
        'playerId': id,
      });
      if (value != null && id == _id) timing?.frame = value;
    } on PlatformException {
    } on MissingPluginException {}
  }

  bool _anonymousDenial = false;
  bool get canRetryDirect => _anonymousDenial && anonymousCdnSource(_source);
  String get dataSource => _source.uri!;
  final _backend = VideoPlayerPlatform.instance;
  static VideoPlayerPlatform? _installed;
  static Future<void>? _setup;
  int? _id;
  int? get playerId => _id;
  final _ready = Completer<void>();
  PlaybackPhase _phase = PlaybackPhase.creating;
  PlaybackPhase get phase => _phase;
  bool get _live => _phase == PlaybackPhase.ready;
  StreamSubscription<VideoEvent>? _events;
  StreamSubscription<Duration>? _lengths;
  Timer? _clock, _opening;
  Future<Duration?>? _reading;
  bool _requested = false;
  int _intent = 0;

  bool get playing =>
      _live &&
      _requested &&
      !value.isCompleted &&
      (value.isPlaying || value.isBuffering);
  Duration get current => value.position;
  bool get lengthKnown => value.duration > Duration.zero;
  Duration get target => seeks.target;
  bool get confirming =>
      seeks.phase == SeekPhase.sending || seeks.phase == SeekPhase.confirming;
  bool get hasManualIntent => seeks.pending;
  bool get seekUnavailable => seeks.unavailable;
  bool Function()? active;
  Future<void> Function()? beforePlay;
  void Function(Duration)? onSeekFailure;
  void Function(bool manual, Duration actual)? onConfirmed;

  late final seeks = PlaybackSeeks(
    position: () => current,
    duration: () => value.duration,
    canSend: () => _live && (active?.call() ?? true),
    sample: () => position,
    send: (to, known) async {
      final operation = known
          ? _backend.seekTo(_id!, to).then((_) => true)
          : host.seekWithoutLength(_id!, to);
      return await _untilReleased(operation) ?? false;
    },
    failed: (to) => onSeekFailure?.call(to),
    changed: () {
      if (!_live) return;
      _syncClock();
      notifyListeners();
    },
  );

  Future<void> initialize({Duration timeout = const Duration(seconds: 20)}) {
    if (_phase == PlaybackPhase.creating && _opening == null) {
      _opening = Timer(timeout, () => _fail(TimeoutException('open_timeout')));
      unawaited(_connect().catchError(_fail));
    }
    return _ready.future;
  }

  Future<void> _connect() async {
    if (_installed != _backend) {
      _installed = _backend;
      _setup = Future.sync(_backend.init);
    }
    try {
      await _setup;
    } catch (_) {
      if (_installed == _backend) _installed = null;
      rethrow;
    }
    if (_phase != PlaybackPhase.creating) return;
    await _backend.setMixWithOthers(_mix);
    if (_phase != PlaybackPhase.creating) return;
    final source = await _nativeSource();
    if (_phase != PlaybackPhase.creating) return;
    final id = await _backend.createWithOptions(
      VideoCreationOptions(
        dataSource: source,
        viewType: VideoViewType.textureView,
      ),
    );
    if (id == null) throw StateError('Missing native player');
    if (_phase != PlaybackPhase.creating) {
      await _backend.dispose(id);
      return;
    }
    _id = id;
    _events = _backend.videoEventsFor(id).listen(_event, onError: _fail);
  }

  Future<DataSource> _nativeSource() async {
    final uri = Uri.parse(dataSource);
    final site = siteOf(
      Uri.tryParse(_source.httpHeaders['Referer'] ?? '') ?? Uri(),
    );
    timing?.path = '原生直连';
    if ((_direct && anonymousCdnSource(_source)) ||
        !mediaDestination(site, uri) ||
        !host.mediaSession(site))
      return _source;
    if (_learn &&
        startupMemory.valid(_stamp) &&
        anonymousCdnSource(_source) &&
        startupMemory.prefer(_key)) {
      // Never apply a public route hint to an authenticated request.
      try {
        final cookie = await host
            .mediaCookies(uri)
            .timeout(const Duration(milliseconds: 350));
        if ((cookie == null || cookie.isEmpty) && startupMemory.valid(_stamp)) {
          _preferred = true;
          timing?.path = '优先直连';
          return _source;
        }
      } catch (_) {
        /* keep session handling when the store is unavailable */
      }
    }
    if (_phase != PlaybackPhase.creating) return _source;
    timing?.path = '会话代理';
    final session = await MediaSession.open(
      uri,
      allowed: (url) => mediaDestination(site, url),
      cookies: host.mediaCookies,
      timing: timing,
      headers: _source.httpHeaders,
    );
    if (_phase != PlaybackPhase.creating) {
      session.close();
      return _source;
    }
    _session = session;
    // A definitive rejection of the entry playlist does not need another
    // decoder retry or desktop HEAD probe. Never act on a variant or segment.
    if (_learn && anonymousCdnSource(_source)) {
      session.onEntryDenied = () {
        if (_phase == PlaybackPhase.creating && identical(session, _session)) {
          _fail(PlatformException(code: 'video', message: 'access_denied'));
        }
      };
    }
    return DataSource(
      sourceType: DataSourceType.network,
      uri: session.local.toString(),
      formatHint: _source.formatHint,
    );
  }

  void _event(VideoEvent event) {
    if (_phase == PlaybackPhase.creating &&
        event.eventType == VideoEventType.initialized) {
      _opening?.cancel();
      timing?.ready = timing?.elapsed;
      _phase = PlaybackPhase.ready;
      _ready.complete();
      value = value.copyWith(
        isInitialized: true,
        duration: event.duration?.isNegative == false
            ? event.duration
            : Duration.zero,
        size: event.size,
        rotationCorrection: event.rotationCorrection,
      );
      return;
    }
    if (!_live) return;
    switch (event.eventType) {
      case VideoEventType.completed:
        if (value.isLooping) return;
        _requested = false;
        _intent++;
        seeks.cancel();
        value = value.copyWith(
          isCompleted: true,
          isPlaying: false,
          isBuffering: false,
        );
        _syncClock();
      case VideoEventType.bufferingStart:
        value = value.copyWith(isBuffering: true);
      case VideoEventType.bufferingEnd:
        value = value.copyWith(isBuffering: false);
      case VideoEventType.bufferingUpdate:
        value = value.copyWith(buffered: event.buffered);
      case VideoEventType.isPlayingStateUpdate:
        value = value.copyWith(
          isPlaying: _requested && event.isPlaying == true,
        );
      case VideoEventType.initialized:
      case VideoEventType.unknown:
        break;
    }
  }

  void _fail(Object error) {
    if (!_live && _phase != PlaybackPhase.creating) return;
    final starting = timing?.measuring == true && !value.isCompleted;
    final requested = _requested;
    if (starting) timing!.failed = timing!.elapsed;
    if (_preferred || _direct) _recordRoute(false);
    _anonymousDenial =
        (_phase == PlaybackPhase.creating || starting) &&
        _session?.anonymousDenial == true;
    _phase = PlaybackPhase.failed;
    _opening?.cancel();
    _requested = false;
    _clock?.cancel();
    if (starting) {
      seeks.retire();
    } else {
      seeks.dispose();
    }
    if (!_ready.isCompleted) _ready.completeError(error);
    value = value.copyWith(
      isPlaying: false,
      isBuffering: false,
      errorDescription: error is PlatformException
          ? error.message ?? error.code
          : error is TimeoutException
          ? 'timeout'
          : 'video',
    );
    unawaited(_release());
    if (starting) onStartupFailure?.call(error, requested);
  }

  void watchLength([Stream<Duration>? updates]) {
    if (!_live) return;
    _lengths?.cancel();
    _lengths = (updates ?? host.durations(_id!)).listen((length) {
      if (!_live || length <= Duration.zero || length == value.duration) return;
      value = value.copyWith(duration: length);
      unawaited(prepare());
    }, onError: (Object _) {});
  }

  Future<void> prepare() async {
    if (!_live) return;
    await seeks.flush();
    if (_live && !confirming && !seeks.pending && !value.isCompleted)
      await beforePlay?.call();
  }

  Future<void> play() async {
    if (!_live) return;
    final ticket = ++_intent;
    if (value.isCompleted && !confirming && !seeks.pending) {
      await userSeek(Duration.zero);
    } else {
      await prepare();
    }
    if (!_live || ticket != _intent || active?.call() == false) return;
    _requested = true;
    value = value.copyWith(isPlaying: true, isCompleted: false);
    _syncClock();
    await _command(_backend.play);
  }

  Future<void> pause() async {
    _intent++;
    _requested = false;
    if (!_live) return;
    final stalled = value.isBuffering && !value.isPlaying;
    value = value.copyWith(isPlaying: false);
    if (stalled) notifyListeners();
    _syncClock();
    await _command(_backend.pause);
  }

  // Stop waiting for unresponsive handles immediately on disposal. Platform
  // work can still finish later. Seek serialization is owned by PlaybackSeeks.
  final _pending = <void Function()>{};
  Future<T?> _untilReleased<T>(Future<T> operation, [Duration? limit]) async {
    final stop = Completer<T?>();
    void cancel() => stop.complete(null);
    _pending.add(cancel);
    try {
      final pending = Future.any<T?>([operation, stop.future]);
      return await (limit == null ? pending : pending.timeout(limit));
    } finally {
      _pending.remove(cancel);
    }
  }

  Future<void> _command(Future<void> Function(int) action) async {
    if (!_live) return;
    try {
      await _untilReleased(action(_id!), const Duration(seconds: 5));
    } catch (error) {
      _fail(error);
    }
  }

  Future<void> setVolume(double volume) async {
    if (!_live) return;
    value = value.copyWith(volume: volume);
    await _command((id) => _backend.setVolume(id, volume));
  }

  Future<void> setLooping(bool looping) async {
    if (!_live) return;
    value = value.copyWith(isLooping: looping);
    await _command((id) => _backend.setLooping(id, looping));
  }

  Future<void> setPlaybackSpeed(double speed) async {
    if (!_live) return;
    value = value.copyWith(playbackSpeed: speed);
    await _command((id) => _backend.setPlaybackSpeed(id, speed));
  }

  Future<void> deferStep(Duration step) => seeks.step(step);
  void deferFraction(double fraction) => seeks.fraction(fraction);
  Future<void> userSeek(Duration to) => seeks.seek(to);
  Future<void> seekTo(Duration to) => seeks.seek(to, manual: false);

  void _syncClock() {
    if (!_live || !(_requested || confirming)) {
      _clock?.cancel();
      _clock = null;
      return;
    }
    _clock ??= Timer.periodic(const Duration(milliseconds: 200), (_) {
      unawaited(position);
    });
  }

  Future<Duration?> get position {
    if (!_live || seeks.phase == SeekPhase.sending) return Future.value();
    return _reading ??= _readPosition().whenComplete(() => _reading = null);
  }

  Future<Duration?> _readPosition() async {
    final revision = seeks.revision;
    Duration actual;
    try {
      final sample = await _untilReleased(
        _backend.getPosition(_id!),
        const Duration(seconds: 1),
      );
      if (sample == null) return null;
      actual = sample;
    } catch (_) {
      return null;
    }
    if (!_live || revision != seeks.revision || actual.isNegative) return null;
    final sample = seeks.classify(actual, value.isPlaying);
    if (sample == ClockSample.stale) return null;
    final landed = sample != ClockSample.progress;
    if (!landed &&
        _requested &&
        actual > current &&
        !seeks.recovering &&
        timing?.measuring == true) {
      timing!.advance = timing!.elapsed;
      onStartupFailure = null;
      _recordRoute(_preferred || _direct);
      if (Platform.isAndroid) unawaited(_readFrame(_id!));
      onProgress?.call();
    }
    if (landed) _syncClock();
    if (current != actual || (landed && value.isCompleted)) {
      value = value.copyWith(
        position: actual,
        isCompleted: landed ? false : null,
      );
    } else if (landed) {
      notifyListeners();
    }
    if (_live && landed)
      onConfirmed?.call(sample == ClockSample.manual, actual);
    return actual;
  }

  Future<void> _release() async {
    final id = _id;
    _id = null;
    _session?.close();
    _session = null;
    for (final cancel in _pending) {
      cancel();
    }
    _pending.clear();
    unawaited(_lengths?.cancel());
    unawaited(_events?.cancel());
    if (id != null) {
      try {
        await _backend.dispose(id);
      } on PlatformException {
        // The native view may have already been removed during shutdown.
      }
    }
  }

  @override
  Future<void> dispose() async {
    if (_phase == PlaybackPhase.disposed) return;
    _phase = PlaybackPhase.disposed;
    _opening?.cancel();
    _clock?.cancel();
    seeks.dispose();
    if (!_ready.isCompleted) _ready.complete();
    super.dispose();
    await _release();
  }
}

/// Keep the native view stable while the timeline notifies the controls.
class PlaybackView extends StatelessWidget {
  const PlaybackView(this.controller, {super.key});
  final PlaybackController controller;
  @override
  Widget build(BuildContext context) {
    final id = controller._id;
    if (id == null) return const SizedBox.shrink();
    final child = controller._backend.buildViewWithOptions(
      VideoViewOptions(playerId: id),
    );
    final angle = controller.value.rotationCorrection;
    return angle == 0
        ? child
        : RotatedBox(quarterTurns: angle ~/ 90, child: child);
  }
}
