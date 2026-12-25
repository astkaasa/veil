import 'dart:async';

import 'package:video_player/video_player.dart';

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
  bool _closed = false;

  void watchLength(
    Stream<Duration> updates, {
    void Function(Duration?, bool)? onLength,
  }) {
    if (_closed || lengthKnown) return;
    _lengths?.cancel();
    _lengths = updates.listen(
      (length) {
        if (_closed ||
            value.hasError ||
            length <= Duration.zero ||
            length == value.duration)
          return;
        final manual = hasManualIntent;
        final request = acceptDuration(length);
        onLength?.call(request, manual);
      },
      onError: (Object _) {
        // A metadata failure must not interrupt a playable stream.
      },
    );
  }

  double? _fraction;
  Duration? _offset;
  Timer? _wait;
  bool _unavailable = false;
  bool get seekUnavailable => _unavailable;
  bool get hasManualIntent => _offset != null || _unavailable;

  // Limit the entire burst, not each tap. A very late playlist must never
  // unexpectedly apply a seek after we have reported it as unavailable.
  void _waitForLength() {
    _wait ??= Timer(const Duration(seconds: 8), () {
      _wait = null;
      _offset = null;
      _fraction = null;
      _unavailable = true;
      notifyListeners();
    });
  }

  void deferFraction(double fraction) {
    if (_unavailable) return;
    _fraction = fraction.clamp(0.0, 1.0);
    _offset = Duration.zero;
    _waitForLength();
  }

  void deferStep(Duration step) {
    if (_unavailable) return;
    _offset = (_offset ?? current) + step;
    if (_fraction == null && _offset!.isNegative) _offset = Duration.zero;
    _waitForLength();
  }

  Future<void> userSeek(Duration to) async {
    if (_unavailable) return;
    _fraction = null;
    if (!lengthKnown) {
      _offset = to;
      _waitForLength();
      return;
    }
    await seekTo(to);
  }

  Duration? acceptDuration(Duration duration) {
    if (duration <= Duration.zero || _closed) return null;
    final offset = _offset;
    final fraction = _fraction;
    _wait?.cancel();
    _wait = null;
    _offset = null;
    _fraction = null;
    _unavailable = false;
    value = value.copyWith(
      duration: duration,
      position: current > duration ? duration : current,
      isCompleted: lengthKnown && value.isCompleted,
    );
    if (offset == null) return null;
    final requested = duration * (fraction ?? 0) + offset;
    return Duration(
      milliseconds: requested.inMilliseconds.clamp(0, duration.inMilliseconds),
    );
  }

  int _serial = 0, _sample = 0, _applied = 0;
  Duration? _expected, _candidate;
  Duration _origin = Duration.zero;
  Timer? _expiry;
  bool get confirming => _expected != null;

  void _confirmed() {
    _expiry?.cancel();
    _candidate = _expected = null;
  }

  @override
  Future<void> seekTo(Duration to) async {
    // Only userSeek may queue a manual seek. Ignore play()'s synthetic reset.
    if (!lengthKnown || _closed) return;
    final ticket = ++_serial;
    _confirmed();
    _origin = current;
    _expected = to;
    _expiry = Timer(const Duration(seconds: 3), () {
      _confirmed();
      notifyListeners();
    });
    try {
      await super.seekTo(to);
    } catch (_) {
      if (ticket == _serial) _confirmed();
      rethrow;
    }
  }

  bool _landed(Duration result, Duration expected) {
    final error = (result - expected).abs();
    if (error <= const Duration(seconds: 1)) return true;
    // HLS may land on an earlier keyframe. Accept moving samples on the
    // target side of the jump, never a single stale sample from the origin.
    final previous = _candidate;
    if (error >= (result - _origin).abs() ||
        error > const Duration(seconds: 6)) {
      _candidate = null;
      return false;
    }
    _candidate = result;
    return previous != null &&
        result > previous &&
        result - previous < const Duration(seconds: 2);
  }

  @override
  Future<Duration?> get position async {
    final ticket = _serial, sample = ++_sample;
    final result = await super.position;
    if (_closed ||
        ticket != _serial ||
        result == null ||
        sample <= _applied ||
        result.isNegative ||
        value.hasError)
      return null;
    _applied = sample;
    if (!lengthKnown) {
      // Publish directly and skip the plugin's duration clamp. This notifies
      // the clock and stall detector without synthesizing a completed event.
      if (value.isPlaying && result != current) {
        value = value.copyWith(position: result, isCompleted: false);
      }
      return null;
    }
    final expected = _expected;
    if (expected != null) {
      if (!_landed(result, expected)) return null;
      _confirmed();
      notifyListeners();
    }
    return result;
  }

  @override
  Future<void> dispose() {
    _closed = true;
    _serial++;
    _lengths?.cancel();
    _wait?.cancel();
    _confirmed();
    return super.dispose();
  }
}
