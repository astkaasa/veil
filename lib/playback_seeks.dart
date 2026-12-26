import 'dart:async';

/// A percentage needs a timeline. Absolute timestamps can be attempted earlier.
typedef _SeekRequest = ({Duration offset, double? fraction, bool manual});

enum SeekPhase { idle, waiting, sending, confirming, recovering }

enum ClockSample { stale, progress, manual, resume }

/// One writer for resume, keyboard, timeline, chapters and drag previews.
/// Only a decoder sample can confirm a request. Sending it never moves the clock.
class PlaybackSeeks {
  PlaybackSeeks({
    required this.send,
    required this.sample,
    required this.changed,
    required this.failed,
    required this.canSend,
    required this.position,
    required this.duration,
  });

  final Future<bool> Function(Duration, bool) send;
  final Future<Duration?> Function() sample;
  final void Function() changed;
  final void Function(Duration target) failed;
  final bool Function() canSend;
  final Duration Function() position, duration;

  _SeekRequest? _next;
  _Landing? _landing;
  Completer<void>? _batch;
  Timer? _check, _watchdog;
  void Function()? onBlocked;
  bool _replaced = false;

  void _replaceIfBlocked() {
    if (_closed ||
        !recovering ||
        _watchdog?.isActive != false ||
        (_next == null && _late == null) ||
        !canSend())
      return;
    _watchdog = null;
    if (_replaced) {
      failed(target);
    } else {
      onBlocked?.call();
    }
  }

  _Landing? _late;
  _Deadline? _deadline;
  bool _closed = false;
  int _generation = 0;
  // While the decoder is unresponsive its reported clock may reset or
  // drift. Keep the last pre-command position separate from the new target.
  Duration? _blockedOrigin;
  bool get recovering => _blockedOrigin != null;
  Duration get checkpoint => _blockedOrigin ?? position();
  bool unavailable = false;
  int revision = 0;

  bool get _known => duration() > Duration.zero;
  // Derive the phase from the owned work so flags cannot contradict it.
  SeekPhase get phase {
    if (recovering) return SeekPhase.recovering;
    if (_batch != null) return SeekPhase.sending;
    if (_landing != null) return SeekPhase.confirming;
    return _next == null ? SeekPhase.idle : SeekPhase.waiting;
  }

  // A waiting gesture temporarily defers history. Only a command sent to a
  // known timeline or accepted by a durationless player consumes this handle's
  // resume opportunity. An inherited gesture can still expire before either.
  bool _resumeConsumed = false;
  bool get canResume => !_closed && !_resumeConsumed && phase == SeekPhase.idle;
  bool get pending => _next != null;
  Duration get target => _next != null && _next!.fraction == null
      ? _next!.offset
      : _landing?.target ?? _late?.target ?? position();

  Future<void> step(Duration delta) {
    final base = _next;
    final offset = (base?.offset ?? target) + delta;
    return _submit((
      offset: base?.fraction == null && offset.isNegative
          ? Duration.zero
          : offset,
      fraction: base?.fraction,
      manual: true,
    ));
  }

  Future<void> seek(Duration offset, {bool manual = true}) =>
      _submit((offset: offset, fraction: null, manual: manual));

  void fraction(double f) {
    unawaited(
      _submit((offset: Duration.zero, fraction: f.clamp(0, 1), manual: true)),
    );
  }

  Future<void> _submit(_SeekRequest request) {
    if (_closed) return Future.value();
    _clearLanding();
    unavailable = false;
    _generation++;
    _next = request;
    if (recovering) failed(request.offset);
    if (!_known && !recovering) _deadline ??= _Deadline(this);
    changed();
    return flush();
  }

  // Preserve an outstanding gesture and its original deadline when switching
  // quality. In-flight callbacks on the old player cannot update the new one.
  void inherit(PlaybackSeeks old) {
    // Manual reload, automatic recovery and a quality switch share the
    // replacement budget until the decoder confirms the migrated target.
    _replaced = old.recovering || old._replaced;
    _next = old._outstanding;
    _deadline = old._deadline;
    _deadline?.owner = this;
    old._deadline = null;
  }

  _SeekRequest? get _outstanding {
    final last = _landing ?? _late;
    return _next ??
        (last == null
            ? null
            : (offset: last.target, fraction: null, manual: last.manual));
  }

  // Freeze a failed handle until its owner replaces or disposes it. Only the
  // original deadline may still expire, so a retry never extends a gesture.
  void retire() {
    _closed = true;
    _watchdog?.cancel();
    _next = _outstanding;
    _late = null;
    _clearLanding();
  }

  void _expire() {
    _deadline = null;
    _next = null;
    unavailable = !_known;
    changed();
  }

  void _clearDeadline() {
    _deadline?.timer.cancel();
    _deadline = null;
  }

  /// All overlapping callers finish together, after the latest dispatch.
  Future<void> flush() {
    if (recovering) {
      // A timeout in the background must wait for the next foreground prepare.
      _replaceIfBlocked();
      return Future.value();
    }
    if (_closed || !canSend()) return Future.value();
    if (_known) {
      _clearDeadline();
      if (unavailable) {
        unavailable = false;
        changed();
      }
    }
    if (!_known && _next != null) _deadline ??= _Deadline(this);
    if (_batch != null) return _batch!.future;
    if (_next == null || (!_known && _next!.fraction != null))
      return Future.value();
    final done = _batch = Completer<void>();
    unawaited(_drain(done));
    return done.future;
  }

  Future<void> _drain(Completer<void> done) async {
    try {
      while (!_closed && _next != null && canSend()) {
        final request = _next!;
        final known = _known;
        if (!known && request.fraction != null) break;
        final raw = duration() * (request.fraction ?? 0) + request.offset;
        final to = raw.isNegative
            ? Duration.zero
            : known && raw > duration()
            ? duration()
            : raw;
        final origin = position();
        revision++;
        if (known) _resumeConsumed = true;
        bool accepted;
        final command = Future.sync(() => send(to, known));
        try {
          accepted = await command.timeout(const Duration(seconds: 3));
        } on TimeoutException {
          if (_closed || _next == null) break;
          // Release UI waiters but retain the single native writer. The
          // command may still succeed. Never race it with another seek.
          _blockedOrigin = origin;
          final lateLanding = _next == request
              ? _Landing(origin, to, request.manual)
              : null;
          if (lateLanding != null) _next = null;
          _late = lateLanding;
          _clearDeadline();
          // A blocked writer is independent of the unknown-timeline deadline.
          // Only its owner can replace it, never issue a concurrent native seek.
          _watchdog = Timer(const Duration(seconds: 8), _replaceIfBlocked);
          failed(to);
          unawaited(_recover(command, lateLanding));
          break;
        } catch (_) {
          if (!_closed && _next == request) {
            _next = null;
            _clearDeadline();
            failed(to);
          }
          continue;
        }
        if (_closed || _next != request) continue;
        if (!accepted) {
          if (!known && _known) continue;
          break;
        }
        _next = null;
        _clearDeadline();
        _confirm(_Landing(origin, to, request.manual));
      }
    } finally {
      _batch = null;
      revision++;
      if (!_closed) changed();
      done.complete();
    }
  }

  void _confirm(_Landing landing) {
    _resumeConsumed = true;
    _landing = landing;
    _check = Timer(const Duration(seconds: 3), () async {
      // Sample even when paused. An imprecise final position still
      // belongs on the clock, but does not confirm an unrelated target.
      landing.finalRead = true;
      await sample();
      if (_landing != landing) return;
      _clearLanding();
      changed();
      failed(landing.target);
    });
  }

  Future<void> _recover(Future<bool> command, _Landing? landing) async {
    final generation = _generation;
    var accepted = false;
    try {
      accepted = await command;
    } catch (_) {
      // The user has already been notified of the slow seek.
    }
    if (_closed) return;
    _watchdog?.cancel();
    _watchdog = null;
    _late = null;
    _blockedOrigin = null;
    if (!_known && _next != null) _deadline ??= _Deadline(this);
    revision++;
    if (accepted &&
        generation == _generation &&
        _next == null &&
        landing != null)
      _confirm(landing);
    changed();
    if (_next != null) {
      await flush();
    } else {
      await sample();
    }
  }

  ClockSample classify(Duration sample, bool playing) {
    if (phase == SeekPhase.sending || _closed) return ClockSample.stale;
    final landing = _landing;
    if (landing == null) return ClockSample.progress;
    if (!landing.matches(sample, playing)) {
      return landing.finalRead ? ClockSample.progress : ClockSample.stale;
    }
    _clearLanding();
    _replaced = false;
    return landing.manual ? ClockSample.manual : ClockSample.resume;
  }

  void _clearLanding() {
    _check?.cancel();
    _landing = null;
  }

  void cancel() {
    _watchdog?.cancel();
    _watchdog = null;
    _late = null;
    _generation++;
    revision++;
    _next = null;
    _clearDeadline();
    _clearLanding();
  }

  void dispose() {
    _closed = true;
    cancel();
  }
}

class _Deadline {
  _Deadline(this.owner) {
    timer = Timer(const Duration(seconds: 8), () => owner._expire());
  }
  PlaybackSeeks owner;
  late final Timer timer;
}

class _Landing {
  _Landing(this.origin, this.target, this.manual);
  final Duration origin, target;
  final bool manual;
  Duration? _previous;
  bool finalRead = false;
  bool matches(Duration sample, bool playing) {
    if (sample == target) return true;
    final error = (sample - target).abs();
    if (sample == origin) return false;
    final distance = (target - origin).abs();
    if (distance <= const Duration(seconds: 1) &&
        error <= const Duration(seconds: 1) &&
        (target > origin) == (sample > origin))
      return true;
    if (error >= distance) return false;
    if (error <= const Duration(seconds: 1)) return true;
    final previous = _previous;
    _previous = sample;
    if (previous == null || error >= (sample - origin).abs()) return false;
    // HLS keyframes can be imprecise. A paused decoder may stay at one frame.
    return playing
        ? sample > previous && sample - previous < const Duration(seconds: 2)
        : sample == previous;
  }
}
