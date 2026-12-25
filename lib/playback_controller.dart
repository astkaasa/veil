import 'dart:async';

import 'package:video_player/video_player.dart';

import 'platform.dart';

/// The deadline belongs to the gesture, even across a change of source.
class _Jump {
  _Jump(this.owner) {
    timer = Timer(const Duration(seconds: 8), () => owner._expired());
  }
  PlaybackController owner;
  late final Timer timer;
  double? fraction;
  Duration offset = Duration.zero;
}

/// Keep a real clock even when a playlist has not announced its length.
/// video_player 2.9 otherwise clamps every sample to zero and treats it as EOF.
class PlaybackController extends VideoPlayerController {
  PlaybackController(
    super.url, {
    super.httpHeaders,
    super.formatHint,
    super.videoPlayerOptions,
  }) : super.networkUrl();
  PlaybackController.file(super.file, {super.videoPlayerOptions})
    : super.file();

  bool get lengthKnown => value.duration > Duration.zero;
  Duration get current => value.position;
  StreamSubscription<Duration>? _lengths;
  bool _closed = false, _playRequested = false;

  // Media3 reports isPlaying=false during a stall, even with playWhenReady.
  bool get playing =>
      !value.hasError &&
      !value.isCompleted &&
      (value.isPlaying || (_playRequested && value.isBuffering));

  @override
  Future<void> play() async {
    if (_closed || value.hasError) return;
    _playRequested = true;
    await super.play();
  }

  @override
  Future<void> pause() async {
    if (_closed || value.hasError) return;
    _playRequested = false;
    await super.pause();
    // If the platform already reported false, super.pause didn't change value.
    if (!_closed && value.isBuffering) notifyListeners();
  }

  void watchLength(
    Stream<Duration> updates, {
    void Function(Duration?)? onLength,
  }) {
    if (_closed) return;
    _lengths?.cancel();
    _lengths = updates.listen(
      (length) {
        if (_closed ||
            value.hasError ||
            length <= Duration.zero ||
            length == value.duration)
          return;
        final requested = acceptDuration(length);
        onLength?.call(requested);
      },
      onError: (Object _) {
        // A metadata failure must not interrupt a playable stream.
      },
    );
  }

  _Jump? _pending;
  bool _unavailable = false;
  void Function()? onUserSeek;
  bool get seekUnavailable => _unavailable;
  bool get hasManualIntent => _pending != null;

  void inheritJump(PlaybackController old) {
    _pending = old._pending;
    _pending?.owner = this;
    old._pending = null;
  }

  void _expired() {
    _pending = null;
    _unavailable = true;
    notifyListeners();
  }

  void cancelJump() {
    _pending?.timer.cancel();
    _pending = null;
  }

  void deferFraction(double fraction) {
    if (_closed || _unavailable) return;
    final jump = _pending ??= _Jump(this);
    jump.fraction = fraction.clamp(0.0, 1.0);
    jump.offset = Duration.zero;
  }

  Future<void> deferStep(Duration step) async {
    if (_closed || _unavailable) return;
    final jump = _pending;
    if (jump?.fraction != null) {
      jump!.offset += step;
      return;
    }
    final next = (jump?.offset ?? current) + step;
    await userSeek(next.isNegative ? Duration.zero : next);
  }

  Future<void> userSeek(Duration to) async {
    if (_closed || _unavailable || value.hasError) return;
    if (lengthKnown) {
      onUserSeek?.call();
      return seekTo(to);
    }
    final jump = _pending ??= _Jump(this);
    jump.fraction = null;
    jump.offset = to;
    // Only explicit absolute targets may bypass video_player's zero clamp.
    // A percentage still requires a duration. Non-seekable streams keep waiting.
    final sent = await host.seekWithoutLength(dataSource, to);
    if (!sent ||
        _closed ||
        value.hasError ||
        _pending != jump ||
        jump.offset != to ||
        jump.fraction != null)
      return;
    cancelJump();
    onUserSeek?.call();
    _beginConfirmation(to);
    value = value.copyWith(position: to, isCompleted: false);
  }

  Duration? acceptDuration(Duration duration) {
    if (duration <= Duration.zero || _closed) return null;
    final jump = _pending;
    cancelJump();
    _unavailable = false;
    value = value.copyWith(
      duration: duration,
      position: current > duration ? duration : current,
    );
    if (jump == null) return null;
    final requested = duration * (jump.fraction ?? 0) + jump.offset;
    return Duration(
      milliseconds: requested.inMilliseconds.clamp(0, duration.inMilliseconds),
    );
  }

  int _serial = 0, _sample = 0, _applied = 0;
  Duration? _expected, _candidate, _queued;
  Duration _origin = Duration.zero;
  Timer? _expiry, _probe;
  bool _sending = false;
  int _stable = 0;
  bool get confirming => _sending || _expected != null;
  bool get sending => _sending;
  Duration get target => _queued ?? _expected ?? current;

  void _confirmed() {
    _expiry?.cancel();
    _probe?.cancel();
    _candidate = _expected = null;
    _stable = 0;
  }

  void _beginConfirmation(Duration to) {
    _confirmed();
    final ticket = ++_serial;
    _origin = current;
    _expected = to;
    // video_player stops polling while paused. Sample the decoder ourselves
    // and reconcile once at expiry instead of assuming an exact landing.
    _probe = Timer.periodic(const Duration(milliseconds: 300), (_) {
      if (!value.isPlaying) unawaited(_reconcile(ticket));
    });
    _expiry = Timer(
      const Duration(seconds: 3),
      () => _reconcile(ticket, last: true),
    );
  }

  Future<void> _reconcile(int ticket, {bool last = false}) async {
    if (_closed || ticket != _serial || _expected == null) return;
    Duration? result;
    try {
      result = await _read(
        last: last,
      ).timeout(const Duration(milliseconds: 400));
    } catch (_) {
      // A failed position read should not break playback or hold a timer.
    }
    if (_closed || ticket != _serial) return;
    if (last && confirming) {
      _confirmed();
      notifyListeners();
    }
    if (result != null && !value.hasError && !value.isCompleted) {
      value = value.copyWith(position: result);
    }
  }

  @override
  Future<void> seekTo(Duration to) async {
    // Ignore play()'s synthetic reset when there is no duration.
    if (!lengthKnown || _closed || value.hasError) return;
    _queued = to.isNegative
        ? Duration.zero
        : to > value.duration
        ? value.duration
        : to;
    // super.seekTo writes the target after awaiting the platform. Never
    // allow an older completion to write after a newer one.
    if (_sending) return;
    _sending = true;
    try {
      while (_queued != null && !_closed && !value.hasError) {
        final next = _queued!;
        _queued = null;
        _beginConfirmation(next);
        try {
          await super.seekTo(next);
        } catch (_) {
          _confirmed();
          if (_queued == null && !_closed) rethrow;
        }
      }
    } finally {
      _sending = false;
    }
  }

  bool _landed(Duration result, Duration expected) {
    final error = (result - expected).abs();
    final distance = (expected - _origin).abs();
    if (error == Duration.zero) return true;
    if (error >= distance) {
      _candidate = null;
      return false;
    }
    if (error <= const Duration(seconds: 1)) return true;
    final previous = _candidate;
    _candidate = result;
    _stable = previous == result ? _stable + 1 : 1;
    if (previous == null) return false;
    // A paused keyframe can be stationary. When playing, require movement
    // towards the target side to avoid accepting a stale run near the origin.
    if (!value.isPlaying) {
      return _stable >= 2 &&
          (error < (result - _origin).abs() ||
              _stable >= 4 && distance <= const Duration(seconds: 10));
    }
    return error < (result - _origin).abs() &&
        result > previous &&
        result - previous < const Duration(seconds: 2);
  }

  @override
  Future<Duration?> get position => _read();

  Future<Duration?> _read({bool last = false}) async {
    final ticket = _serial, sample = ++_sample;
    final result = await super.position;
    if (_closed ||
        ticket != _serial ||
        result == null ||
        sample <= _applied ||
        result.isNegative ||
        value.hasError ||
        _sending)
      return null;
    _applied = sample;
    final expected = _expected;
    if (expected != null) {
      if (!_landed(result, expected) &&
          !(last && (result - expected).abs() < (expected - _origin).abs()))
        return null;
      _confirmed();
      notifyListeners();
    }
    if (!lengthKnown) {
      if ((playing || expected != null) &&
          result != current &&
          !value.isCompleted) {
        value = value.copyWith(position: result);
      }
      return null;
    }
    return result > value.duration ? value.duration : result;
  }

  @override
  Future<void> dispose() {
    if (_closed) return Future.value();
    _closed = true;
    _serial++;
    _lengths?.cancel();
    cancelJump();
    _confirmed();
    return super.dispose();
  }
}
