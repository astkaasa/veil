import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';

import 'catalog.dart';
import 'highlights.dart';
import 'playback_controller.dart';
import 'prefs.dart';
import 'quality.dart';
import 'startup.dart';

export 'preview.dart' show ClipPreview;

part 'player_controls.dart';

bool _accessDenied(Object? error) => RegExp(
  r'access_denied|\b(401|403)\b|forbidden',
  caseSensitive: false,
).hasMatch(error.toString());

String playbackFailure(Object? error) {
  final message = error.toString().toLowerCase();
  if (error is TimeoutException || message.contains('timeout'))
    return '视频加载超时，点击刷新播放源';
  if (_accessDenied(error)) return '播放源拒绝访问或已失效，点击重试或使用站点播放器';
  if (message.contains('http_status')) return '播放源暂不可用，点击刷新播放源';
  if (message.contains('network')) return '网络连接失败，请检查网络后重试';
  if (message.contains('decod') ||
      message.contains('parsing') ||
      message.contains('demux'))
    return '无法解析或解码视频，请更换画质或使用站点播放器';
  return '视频源加载失败，点击重试或使用站点播放器';
}

/// A stale Android buffering flag must never cover moving video.
class StallIndicator extends StatefulWidget {
  const StallIndicator(this.position, {super.key});
  final Duration position;
  @override
  State<StallIndicator> createState() => _StallState();
}

class _StallState extends State<StallIndicator> {
  Timer? timer;
  bool visible = false;
  void arm() {
    visible = false;
    timer?.cancel();
    timer = Timer(const Duration(milliseconds: 1300), () {
      if (mounted) setState(() => visible = true);
    });
  }

  @override
  void initState() {
    super.initState();
    arm();
  }

  @override
  void didUpdateWidget(StallIndicator old) {
    super.didUpdateWidget(old);
    if (old.position != widget.position) arm();
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      visible ? const CircularProgressIndicator() : const SizedBox.shrink();
}

class Movie extends StatefulWidget {
  const Movie(
    this.page,
    this.history, {
    this.active = true,
    this.onPlay,
    this.onSitePlayer,
    this.onRetry,
    this.onRefreshSource,
    this.startup,
    super.key,
  });
  final StartupTrace? startup;
  final Future<bool> Function()? onRefreshSource;
  final bool active;
  final VoidCallback? onSitePlayer, onRetry, onPlay;
  final Catalog page;
  final Map<String, int> history;
  @override
  State<Movie> createState() => MovieState();
}

// A source gets a single transport switch. An explicit retry path cannot
// consult a learned preference or switch back to the path it just tried.
enum _Path { automatic, session, direct }

enum _MovieView { loading, controls, error }

class MovieState extends State<Movie> with WidgetsBindingObserver {
  PlaybackController? video;
  bool suggestSite = false;
  bool get accessDenied =>
      failed ? suggestSite : _accessDenied(video?.value.errorDescription);
  String failure = '加载失败，点此重试';
  final _presentation = ValueNotifier(0);
  Route<void>? fullRoute;
  bool entering = false, wantPlay = true, keepingAwake = false;
  Duration? resumedAt;
  Timer? resumeTimer;
  static const speeds = <double>[0.5, 0.75, 1, 1.25, 1.5, 1.75, 2];
  void update(VoidCallback fn) {
    setState(fn);
    _presentation.value++;
  }

  void screen(bool on) {
    if (keepingAwake == on) return;
    keepingAwake = on;
    if (Platform.isAndroid) bridge.invokeMethod<void>('screenOn', on);
  }

  Timer? _stallLimit;
  void playbackChanged() {
    final v = video;
    if (!mounted || v == null) return;
    final playing = widget.active && !appLocked && v.playing;
    if (!playing || v.value.isPlaying) {
      _stallLimit?.cancel();
      _stallLimit = null;
      if (playing && !keepingAwake) widget.onPlay?.call();
      screen(playing);
    } else if (_stallLimit == null) {
      screen(true);
      _stallLimit = Timer(const Duration(seconds: 30), () => screen(false));
    }
    if (v.value.isCompleted ||
        (_resume != null && !v.seeks.recovering && v.current >= _resume!)) {
      _resume = null;
    }
    if (v.value.hasError && v.timing?.trace.current == true)
      startupMemory.evict(widget.page.url);
    if (v.value.hasError || v.value.isCompleted) remember();
  }

  void speedTo(double? value) {
    if (value == null || !mounted) return;
    update(() => speed = value);
    if (ready) video?.setPlaybackSpeed(speed);
  }

  Future<void> restart() async {
    final v = video;
    if (!mounted || v == null || !ready) return;
    resumeTimer?.cancel();
    update(() => resumedAt = null);
    await v.userSeek(Duration.zero);
  }

  void hintResume(Duration position) {
    update(() => resumedAt = position);
    resumeTimer?.cancel();
    resumeTimer = Timer(const Duration(seconds: 5), () {
      if (mounted) update(() => resumedAt = null);
    });
  }

  @override
  void didUpdateWidget(Movie oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active && !widget.active) pause();
    if (!oldWidget.active && widget.active) _retryResume();
    if (privateMode) privateSession = true;
  }

  String quality = '';
  String? nativeChoice;
  List<String> nativeOptions = [];
  bool switching = false;
  int get site => siteOf(Uri.parse(widget.page.url));
  Future<void> discover(PlaybackController v) async {
    if (widget.page.sources.keys.where((key) => heightOf(key) != null).length >
        1) {
      return;
    }
    final options = await trackChoices(v.playerId);
    if (!mounted || video != v || options.isEmpty) return;
    final preference = qualityPrefs[site];
    final choice = options.length == 1
        ? options.single
        : preference == null || preference == '自动'
        ? '自动'
        : preferredChoice(options, preference);
    final chosen =
        options.length == 1 ||
        choice == '自动' ||
        await selectTrack(v.playerId, choice);
    if (!mounted || video != v) return;
    update(() {
      nativeOptions = [if (options.length > 1) '自动', ...options];
      nativeChoice = chosen ? choice : '自动';
    });
  }

  Future<void> switchQuality(String? q) async {
    final v = video;
    if (v == null || q == null || switching || q == (nativeChoice ?? quality)) {
      return;
    }
    update(() => switching = true);
    try {
      if (nativeOptions.isNotEmpty) {
        final ok = await selectTrack(v.playerId, q);
        if (!mounted || video != v) return;
        if (!ok) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('当前视频无法切换到该清晰度')));
          return;
        }
        update(() => nativeChoice = q);
      } else {
        await load(
          q,
          resumePosition,
          autoPlay: v.playing || failed || v.value.hasError,
          fallback: !failed && !v.value.hasError ? quality : null,
        );
        if (!mounted || !ready || quality != q) return;
      }
      await saveQuality(site, q);
    } finally {
      if (mounted) update(() => switching = false);
    }
  }

  List<String> get qualityItems => nativeOptions.isEmpty
      ? sortedChoices(widget.page.sources.keys)
      : nativeOptions;
  Widget qualityControl() {
    final items = qualityItems;
    final current = nativeChoice ?? quality;
    if (items.length == 1) {
      return Tooltip(
        message: '当前视频只有一个可用档位',
        child: Text(
          current == '自动' || current == '默认'
              ? (ready ? '单一画质' : '自动')
              : current,
        ),
      );
    }
    return DropdownButton<String>(
      key: const ValueKey('quality'),
      value: current,
      underline: const SizedBox(),
      items: [
        for (final q in items) DropdownMenuItem(value: q, child: Text(q)),
      ],
      onChanged: switching || _view == _MovieView.loading
          ? null
          : switchQuality,
    );
  }

  double speed = 1;
  // A runtime error stays within the mounted controls (including fullscreen).
  // Only startup failure replaces the whole view with a retry screen.
  _MovieView _view = _MovieView.loading;
  bool get failed => _view == _MovieView.error;
  bool get ready => _view == _MovieView.controls;
  late bool privateSession;
  (int, int, bool)? lastSaved;
  // Protected until a decoder sample confirms a seek or playback catches up.
  Duration? _resume;
  bool _attempted = false;
  Duration get resumePosition =>
      _resume ?? video?.seeks.checkpoint ?? Duration.zero;
  Timer? save;
  late final key = videoKey(widget.page.url);
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    lockState.addListener(_retryResume);
    inPip.addListener(_pipChanged);
    privateSession = privateMode;
    final choices = widget.page.sources;
    final preferred = preferredChoice(choices.keys, qualityPrefs[site]);
    final backup = sortedChoices(
      choices.keys,
    ).where((q) => choices[q] != choices[preferred]).firstOrNull;
    load(
      preferred,
      Duration(milliseconds: privateMode ? 0 : widget.history[key] ?? 0),
      autoPlay: widget.active,
      fallback: backup,
      initial: true,
    );
    save = Timer.periodic(const Duration(seconds: 10), (_) => remember());
  }

  void remember() {
    final value = video?.value;
    if (privateMode) privateSession = true;
    if (privateSession ||
        !ready ||
        value == null ||
        !value.isInitialized ||
        _resume != null)
      return;
    final previous = widget.history[key];
    final pos = resumePosition.inMilliseconds;
    if (pos < 3000 && previous == null) return;
    final snapshot = (pos, value.duration.inMilliseconds, value.isCompleted);
    if (lastSaved == snapshot) return;
    lastSaved = snapshot;
    if (pos >= 3000) {
      watched.remove(key);
      watched[key] = {
        'url': widget.page.url,
        'title': widget.page.title.isEmpty ? '视频' : widget.page.title,
        'pos': pos,
        'duration': value.duration.inMilliseconds,
        'completed': value.isCompleted,
        'date': DateTime.now().millisecondsSinceEpoch,
      };
      if (watched.length > 200) watched.remove(watched.keys.first);
      persist('watched', watched);
    }
    final history = widget.history;
    history.remove(key);
    if (!value.isCompleted && pos >= 3000) {
      history[key] = pos;
    }
    if (history.length > 100) history.remove(history.keys.first);
    host.save('history', jsonEncode(history));
  }

  void _retryResume() {
    if (!appLocked) {
      scheduleMicrotask(() {
        if (mounted && ready) unawaited(video?.prepare());
      });
    }
  }

  Future<void> _applyResume(PlaybackController v) async {
    final target = _resume;
    if (target == null ||
        _attempted ||
        v.active?.call() != true ||
        target >= v.value.duration ||
        v.current >= target)
      return;
    _attempted = true;
    await v.seekTo(target);
  }

  Future<void> load(
    String choice,
    Duration position, {
    bool autoPlay = true,
    String? fallback,
    bool initial = false,
    _Path path = _Path.automatic,
  }) async {
    wantPlay = autoPlay;
    if (ready) remember();
    _resume = position > Duration.zero ? position : null;
    _stallLimit?.cancel();
    _stallLimit = null;
    resumeTimer?.cancel();
    resumedAt = null;
    screen(false);
    nativeOptions = [];
    nativeChoice = null;
    final old = video;
    old?.removeListener(playbackChanged);
    quality = choice;
    final v = PlaybackController(
      Uri.parse(widget.page.sources[choice]!),
      direct: path == _Path.direct,
      timing: widget.startup?.begin(),
      learn: widget.startup != null && path == _Path.automatic,
      httpHeaders: {
        ...mediaHeaders(widget.page.url, widget.page.sources[choice]!),
        if (widget.page.agent != null) 'User-Agent': widget.page.agent!,
        if (siteOf(Uri.parse(widget.page.url)) == 1)
          'Origin': Uri.parse(widget.page.url).origin,
      },
      formatHint:
          Uri.parse(
            widget.page.sources[choice]!,
          ).path.toLowerCase().endsWith('.m3u8')
          ? VideoFormat.hls
          : null,
    );
    if (old != null) v.seeks.inherit(old.seeks);
    // The checkpoint protects history. The inherited gesture alone owns
    // positioning, so never dispatch a second seek to the old checkpoint.
    _attempted = v.seeks.pending;
    video = v;
    v.active = () =>
        mounted && video == v && widget.active && !appLocked && host.foreground;
    v.beforePlay = () => _applyResume(v);
    v.onProgress = () {
      if (video == v &&
          !privateSession &&
          !widget.page.sourceCached &&
          choice == '自动') {
        startupMemory.remember(
          v.timing!.trace.epoch,
          widget.page.url,
          v.dataSource,
          widget.page.agent,
        );
      }
    };
    v.onConfirmed = (manual, actual) {
      _resume = null;
      if (manual && actual.inSeconds < 3) remember();
      if (!manual && initial && v.active!()) hintResume(actual);
    };
    void replaceBlocked() {
      if (!v.active!() || !v.seeks.recovering) return;
      unawaited(load(quality, resumePosition, autoPlay: v.playing, path: path));
    }

    v.seeks.onBlocked = replaceBlocked;
    v.onSeekFailure = (target) {
      if (!v.active!()) return;
      final blocked = v.seeks.recovering;
      final notices = ScaffoldMessenger.maybeOf(context);
      notices?.removeCurrentSnackBar();
      notices?.showSnackBar(
        SnackBar(
          content: Text(blocked ? '定位响应较慢，已保留播放进度' : '跳转失败，已保留播放进度'),
          action: SnackBarAction(
            label: blocked ? '重新加载' : '重试',
            onPressed: blocked
                ? replaceBlocked
                : () {
                    if (v.active!()) unawaited(v.userSeek(target));
                  },
          ),
        ),
      );
    };
    v.addListener(playbackChanged);
    update(() => _view = _MovieView.loading);
    unawaited(old?.dispose());
    Future<void> recover(Object error, {bool? requested}) async {
      if (!mounted || video != v) return;
      screen(false);
      final startup = v.timing;
      final lateError = requested != null;
      final canRecover =
          v.active!() &&
          (startup == null ||
              (startup.trace.current && startup.advance == null)) &&
          (fullRoute?.isCurrent ?? ModalRoute.of(context)?.isCurrent) == true;
      final checkpoint = resumePosition;
      if (lateError) wantPlay = requested;
      if (canRecover &&
          path == _Path.automatic &&
          (v.canRetryDirect || v.usedPreferred)) {
        return load(
          choice,
          checkpoint,
          autoPlay: wantPlay,
          initial: initial,
          fallback: fallback,
          path: v.usedPreferred ? _Path.session : _Path.direct,
        );
      }
      if (!lateError &&
          fallback != null &&
          widget.active &&
          widget.page.sources[fallback] != widget.page.sources[choice]) {
        await load(fallback, checkpoint, autoPlay: wantPlay, initial: initial);
        if (mounted && ready && quality == fallback && widget.active) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('$choice 暂不可用，已切换到 $fallback')),
          );
        }
        return;
      }
      if (canRecover &&
          initial &&
          widget.page.sourceCached &&
          widget.onRefreshSource != null) {
        update(() => _view = _MovieView.loading);
        final refreshed = await widget.onRefreshSource!();
        if (!mounted || video != v) return;
        if (refreshed && v.active!() && startup?.trace.current == true) {
          return load('自动', checkpoint, autoPlay: wantPlay, initial: true);
        }
      } else if (lateError) {
        // Keep the mounted controls and fullscreen error actions.
        return;
      }
      v.removeListener(playbackChanged);
      unawaited(v.dispose());
      update(() {
        suggestSite = _accessDenied(error) && widget.onSitePlayer != null;
        failure = suggestSite ? '播放源拒绝访问，点击使用站点播放器' : playbackFailure(error);
        _view = _MovieView.error;
      });
    }

    try {
      if (!mounted || video != v) return;
      await v.initialize();
      if (!mounted || video != v) return;
      v.watchLength();
      await v.prepare();
      if (!mounted || video != v) return;
      v.timing?.prepared = v.timing?.elapsed;
      if (speed != 1) await v.setPlaybackSpeed(speed);
      if (!mounted || video != v) return;
      if (v.value.hasError) throw StateError(v.value.errorDescription!);
      // Once controls are visible the user can pause even while play() is
      // pending. From here the controller owns delivery of startup failures.
      Future<void>? recovery;
      v.onStartupFailure = (error, requested) {
        recovery = recover(error, requested: requested);
      };
      update(() => _view = _MovieView.controls);
      unawaited(discover(v));
      if (wantPlay &&
          widget.active &&
          !appLocked &&
          (fullRoute?.isCurrent ?? ModalRoute.of(context)?.isCurrent) == true &&
          host.foreground) {
        await v.play();
      }
      if (recovery != null) await recovery;
    } catch (error) {
      await recover(error);
    }
  }

  void pause() {
    wantPlay = false;
    screen(false);
    video?.pause();
    remember();
  }

  void _pipChanged() {
    final state = WidgetsBinding.instance.lifecycleState;
    if (!inPip.value &&
        (state == AppLifecycleState.hidden ||
            state == AppLifecycleState.paused)) {
      pause();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _retryResume();
    final background =
        state == AppLifecycleState.hidden || state == AppLifecycleState.paused;
    if (state == AppLifecycleState.detached ||
        (background && (!inPip.value || appLocked || !widget.active))) {
      pause();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    lockState.removeListener(_retryResume);
    inPip.removeListener(_pipChanged);
    save?.cancel();
    _stallLimit?.cancel();
    resumeTimer?.cancel();
    video?.removeListener(playbackChanged);
    screen(false);
    _presentation.dispose();
    if (Platform.isAndroid) bridge.invokeMethod<void>("brightness", 99.0);
    remember();
    video?.dispose();
    super.dispose();
  }

  VoidCallback? _afterFullscreen;
  void runPlayerAction(VoidCallback action) {
    final route = fullRoute;
    if (route == null) {
      action();
    } else if (route.isCurrent && _afterFullscreen == null) {
      _afterFullscreen = action;
      Navigator.of(context).pop();
    }
  }

  Widget errorView(
    String message, {
    required bool useSite,
    required bool expanded,
  }) {
    final site = widget.onSitePlayer;
    void retry() =>
        runPlayerAction(widget.onRetry ?? () => load(quality, resumePosition));
    return Center(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextButton(
              onPressed: useSite && site != null
                  ? () => runPlayerAction(site)
                  : retry,
              child: Text(message, style: const TextStyle(color: Colors.white)),
            ),
            Wrap(
              alignment: WrapAlignment.center,
              children: [
                if (useSite)
                  TextButton(onPressed: retry, child: const Text('刷新播放源')),
                if (expanded && !useSite && site != null)
                  TextButton(
                    onPressed: () => runPlayerAction(site),
                    child: const Text('站点播放器'),
                  ),
                if (expanded)
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('退出全屏'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> fullscreen() async {
    if (entering || !ready) return;
    entering = true;
    try {
      if (host.desktop) {
        await host.fullscreen(true);
      } else {
        await SystemChrome.setPreferredOrientations([
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      }
      if (!mounted ||
          !widget.active ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      final route = MaterialPageRoute<void>(
        settings: const RouteSettings(name: 'fullscreen'),
        builder: (ctx) => Scaffold(
          backgroundColor: Colors.black,
          body: SafeArea(
            child: ValueListenableBuilder<int>(
              valueListenable: _presentation,
              builder: (_, _, _) {
                if (!mounted) return const SizedBox.shrink();
                if (failed) {
                  return errorView(
                    failure,
                    useSite: suggestSite,
                    expanded: true,
                  );
                }
                if (!ready) {
                  return const Center(child: CircularProgressIndicator());
                }
                return controls(video!, () => Navigator.pop(ctx), true);
              },
            ),
          ),
        ),
      );
      setState(() => fullRoute = route);
      await Navigator.of(context).push(route);
    } finally {
      if (mounted) setState(() => fullRoute = null);
      if (host.desktop) {
        await host.fullscreen(false);
      } else {
        await SystemChrome.setPreferredOrientations([]);
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      }
      entering = false;
      final action = _afterFullscreen;
      _afterFullscreen = null;
      if (mounted &&
          widget.active &&
          !appLocked &&
          ModalRoute.of(context)?.isCurrent == true) {
        action?.call();
      }
    }
  }

  Future<void> playbackMenu(BuildContext context) async {
    final options = qualityItems;
    final choice = await showModalBottomSheet<Object>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('播放速度', style: Theme.of(sheet).textTheme.titleMedium),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final s in speeds)
                      ChoiceChip(
                        label: Text('$s×'),
                        selected: s == speed,
                        showCheckmark: false,
                        onSelected: (_) => Navigator.pop(sheet, s),
                      ),
                  ],
                ),
                if (options.length > 1) ...[
                  const SizedBox(height: 8),
                  Text('清晰度', style: Theme.of(sheet).textTheme.titleMedium),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final q in options)
                        ChoiceChip(
                          label: Text(q),
                          selected: q == (nativeChoice ?? quality),
                          showCheckmark: false,
                          onSelected: (_) => Navigator.pop(sheet, q),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    if (!mounted || !widget.active) return;
    if (choice is double) speedTo(choice);
    if (choice is String) await switchQuality(choice);
  }

  List<Moment> marks = [];
  List<double> fractions = [];
  Duration? markedDuration;
  void updateMarks(Duration duration) {
    if (markedDuration == duration) return;
    markedDuration = duration;
    marks = widget.page.highlights.moments(duration);
    fractions = [
      if (duration.inMilliseconds > 0)
        for (final m in marks) m.at.inMilliseconds / duration.inMilliseconds,
    ];
  }

  Future<void> jumpMenu(BuildContext ctx, PlaybackController v) async {
    bool? namedFilter;
    var input = '';
    String? error;
    final at = await showModalBottomSheet<Duration>(
      context: ctx,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheet) => ValueListenableBuilder<VideoPlayerValue>(
        valueListenable: v,
        builder: (_, state, _) => StatefulBuilder(
          builder: (sheet, redraw) {
            final d = state.duration;
            final pos = state.position;
            updateMarks(d);
            final hasNames = marks.any((m) => m.named);
            final hasUnnamed = marks.any((m) => !m.named);
            final namedOnly = hasNames && (namedFilter ?? true);
            final visible = marks.where((m) => !namedOnly || m.named);
            final previous = visible
                .where((m) => m.at < pos - const Duration(seconds: 2))
                .lastOrNull;
            final next = visible
                .where((m) => m.at > pos + const Duration(seconds: 1))
                .firstOrNull;
            void seek() {
              final parsed = readTime(input);
              if (parsed == null ||
                  (v.lengthKnown && parsed >= v.value.duration)) {
                redraw(
                  () => error = v.lengthKnown
                      ? '请输入 00:00 到 ${time(v.value.duration)} 之间的时间'
                      : '请输入有效时间，例如 01:30',
                );
              } else {
                Navigator.pop(sheet, parsed);
              }
            }

            return Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.viewInsetsOf(sheet).bottom,
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('播放跳转', style: Theme.of(sheet).textTheme.titleLarge),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            onChanged: (value) => input = value,
                            onSubmitted: (_) => seek(),
                            keyboardType: TextInputType.datetime,
                            decoration: InputDecoration(
                              labelText: d > Duration.zero
                                  ? '时间 · ${time(d)}'
                                  : '时间 · 可尝试按秒跳转',
                              hintText: '分:秒 或 时:分:秒',
                              errorText: error,
                              isDense: true,
                              border: const OutlineInputBorder(),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        FilledButton(onPressed: seek, child: const Text('跳转')),
                      ],
                    ),
                    if (marks.isNotEmpty) ...[
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          TextButton.icon(
                            onPressed: previous == null
                                ? null
                                : () => Navigator.pop(sheet, previous.at),
                            icon: const Icon(Icons.skip_previous),
                            label: const Text('上一处'),
                          ),
                          TextButton.icon(
                            onPressed: next == null
                                ? null
                                : () => Navigator.pop(sheet, next.at),
                            icon: const Icon(Icons.skip_next),
                            label: const Text('下一处'),
                          ),
                        ],
                      ),
                      if (hasNames && hasUnnamed)
                        SegmentedButton<bool>(
                          showSelectedIcon: false,
                          segments: const [
                            ButtonSegment(value: true, label: Text('命名片段')),
                            ButtonSegment(value: false, label: Text('全部热点')),
                          ],
                          selected: {namedOnly},
                          onSelectionChanged: (value) =>
                              redraw(() => namedFilter = value.first),
                        ),
                      for (final m in visible)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            m.hot
                                ? Icons.local_fire_department
                                : Icons.bookmark_outline,
                            color: m.hot ? Colors.deepOrange : null,
                          ),
                          title: Text(
                            m.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: Text(time(m.at)),
                          onTap: () => Navigator.pop(sheet, m.at),
                        ),
                    ] else
                      const Padding(
                        padding: EdgeInsets.only(top: 14),
                        child: Text('此视频未提供可用的热度或章节数据'),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
    if (mounted && video == v && at != null) await v.userSeek(at);
  }

  String time(Duration t) =>
      t.toString().split('.').first.replaceFirst(RegExp('^0:'), '');
  Widget controls(PlaybackController v, VoidCallback expand, bool expanded) =>
      _Controls(v, this, expanded, expand, key: ValueKey(v));
  @override
  Widget build(BuildContext context) => Column(
    children: [
      AspectRatio(
        aspectRatio: 16 / 9,
        child: ColoredBox(
          color: Colors.black,
          child: fullRoute != null
              ? const SizedBox.shrink()
              : failed
              ? errorView(failure, useSite: suggestSite, expanded: false)
              : ready
              ? controls(video!, fullscreen, false)
              : const Center(child: CircularProgressIndicator()),
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Wrap(
          alignment: WrapAlignment.end,
          spacing: 12,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (widget.onSitePlayer != null)
              TextButton(
                onPressed: widget.onSitePlayer,
                child: const Text('站点播放器'),
              ),
            qualityControl(),
            DropdownButton<double>(
              value: speed,
              underline: const SizedBox(),
              items: [
                for (final s in speeds)
                  DropdownMenuItem(value: s, child: Text('$s×')),
              ],
              onChanged: speedTo,
            ),
          ],
        ),
      ),
    ],
  );
}
