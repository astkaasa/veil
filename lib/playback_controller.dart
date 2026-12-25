import 'dart:async';

import 'package:video_player/video_player.dart';

/// video_player 2.9 treats position == duration as EOF, even at startup.
/// Keep unknown length distinct from a genuine end on every backend.
class PlaybackController extends VideoPlayerController {
  PlaybackController(
    super.url, {
    super.httpHeaders,
    super.formatHint,
    super.videoPlayerOptions,
  }) : super.networkUrl();

  bool get lengthKnown => value.duration > Duration.zero;
  Duration _observed = Duration.zero;
  Duration get current => lengthKnown ? value.position : _observed;

  // A timeline fraction and subsequent relative keys must compose, even if
  // neither the duration nor a usable slider range is available yet.
  double? _fraction;
  Duration? _offset;
  void deferFraction(double fraction) {
    _fraction = fraction.clamp(0.0, 1.0);
    _offset = Duration.zero;
  }

  void deferStep(Duration step) {
    _offset = (_offset ?? current) + step;
    if (_fraction == null && _offset!.isNegative) _offset = Duration.zero;
  }

  Future<void> userSeek(Duration to) async {
    _fraction = null;
    if (!lengthKnown) {
      _offset = to;
      return;
    }
    _offset = null;
    await seekTo(to);
  }

  Duration? acceptDuration(Duration duration) {
    if (duration <= Duration.zero) return null;
    final first = !lengthKnown;
    final offset = _offset;
    final fraction = _fraction;
    _offset = null;
    _fraction = null;
    value = value.copyWith(
      duration: duration,
      position: first ? _observed : value.position,
      isCompleted: first ? false : value.isCompleted,
    );
    if (offset == null) return null;
    final requested = duration * (fraction ?? 0) + offset;
    return Duration(
      milliseconds: requested.inMilliseconds.clamp(0, duration.inMilliseconds),
    );
  }

  int _serial = 0;
  Duration? _expected;
  Timer? _expiry;

  @override
  Future<void> seekTo(Duration to) async {
    // Manual requests go through userSeek while length is unknown. In
    // particular, play()'s synthetic seekTo(0) must not erase a pending seek.
    if (!lengthKnown) return;
    final ticket = ++_serial;
    _expiry?.cancel();
    _expected = to;
    try {
      await super.seekTo(to);
    } catch (_) {
      if (ticket == _serial) _expected = null;
      rethrow;
    } finally {
      if (ticket == _serial && _expected != null) {
        _expiry = Timer(const Duration(seconds: 3), () => _expected = null);
      }
    }
  }

  @override
  Future<Duration?> get position async {
    final ticket = _serial;
    final result = await super.position;
    if (ticket != _serial || result == null) return null;
    _observed = result;
    // Let the decoder run without synthesizing a completed zero-length video.
    if (!lengthKnown) return null;
    final expected = _expected;
    if (expected != null) {
      if ((result - expected).abs() > const Duration(seconds: 1)) return null;
      _expected = null;
      _expiry?.cancel();
    }
    return result;
  }

  @override
  Future<void> dispose() {
    _serial++;
    _expiry?.cancel();
    return super.dispose();
  }
}
