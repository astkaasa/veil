import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import 'cache.dart';
import 'catalog.dart';
import 'playback_controller.dart';
import 'prefs.dart';
import 'preview_links.dart';

/// Tracks mounted preview targets only. Changing the active clip invalidates
/// at most two overlays, independent of the number of pages already loaded.
class PreviewFocus {
  final _targets = <_PreviewOverlayState>{};
  _PreviewOverlayState? _current;
  Timer? _delay;
  bool _manual = false;

  @visibleForTesting
  int get mountedCount => _targets.length;

  void _select(_PreviewOverlayState? next, {bool manual = false}) {
    _delay?.cancel();
    final old = _current;
    _current = next;
    _manual = manual;
    if (old != next) {
      old?.refresh();
      next?.refresh();
    }
  }

  void stop() => _select(null);
  void dispose() {
    _delay?.cancel();
    _current = null;
    _targets.clear();
  }

  void schedule(bool Function() allowed) {
    _delay?.cancel();
    if (_manual) return;
    _delay = Timer(const Duration(milliseconds: 350), () {
      if (!allowed()) return;
      double best = double.infinity;
      _PreviewOverlayState? candidate;
      for (final state in _targets) {
        if (state.widget.item.clip.isEmpty) continue;
        final box = state.context.findRenderObject() as RenderBox?;
        final viewport =
            Scrollable.maybeOf(state.context)?.context.findRenderObject()
                as RenderBox?;
        if (box == null ||
            !box.attached ||
            !box.hasSize ||
            viewport == null ||
            !viewport.hasSize) {
          continue;
        }
        final rect =
            box.localToGlobal(Offset.zero, ancestor: viewport) & box.size;
        final region = Offset.zero & viewport.size;
        final visible = rect.intersect(region);
        if (visible.height < rect.height * .6 ||
            visible.width < rect.width * .6) {
          continue;
        }
        final distance = (rect.center.dy - region.center.dy).abs();
        if (distance < best ||
            (distance == best && rect.left < region.center.dx)) {
          candidate = state;
          best = distance;
        }
      }
      _select(candidate);
    });
  }
}

class PreviewOverlay extends StatefulWidget {
  const PreviewOverlay(
    this.item,
    this.page,
    this.focus, {
    this.hover = false,
    this.links,
    this.onManualStart,
    super.key,
  });
  final bool hover;
  final PreviewLinks? links;
  final VoidCallback? onManualStart;
  final TileData item;
  final String page;
  final PreviewFocus focus;
  @override
  State<PreviewOverlay> createState() => _PreviewOverlayState();
}

class _PreviewOverlayState extends State<PreviewOverlay> {
  PreviewFocus get focus => widget.focus;
  bool get playing => focus._current == this;

  @override
  void initState() {
    super.initState();
    focus._targets.add(this);
  }

  Timer? _hover;
  void enter() {
    _hover?.cancel();
    _hover = Timer(const Duration(milliseconds: 280), () {
      if (mounted &&
          widget.hover &&
          widget.item.clip.isNotEmpty &&
          TickerMode.of(context) &&
          ModalRoute.of(context)?.isCurrent == true &&
          host.foreground &&
          !playing) {
        focus._select(this);
      }
    });
  }

  void leave() {
    _hover?.cancel();
    if (playing && !focus._manual) focus.stop();
  }

  void refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _hover?.cancel();
    focus._targets.remove(this);
    if (playing) {
      focus._current = null;
      focus._manual = false;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final links = widget.links;
    final page = item.listUrl.isEmpty ? widget.page : item.listUrl;
    final overlay = Stack(
      fit: StackFit.expand,
      children: [
        if (playing)
          IgnorePointer(
            child: ClipPreview(
              item.clip,
              page: page,
              manual: focus._manual,
              key: ValueKey(item.clip),
              recover: links == null
                  ? null
                  : () => links.recover(
                      item,
                      page,
                      manual: focus._manual,
                      active: () => mounted && playing && widget.item == item,
                    ),
              onFinished: () {
                if (mounted && playing) focus.stop();
              },
              onError: () {
                if (!mounted || !playing) return;
                if (focus._manual) {
                  ScaffoldMessenger.of(context)
                    ..removeCurrentSnackBar()
                    ..showSnackBar(
                      const SnackBar(
                        content: Text('预览暂不可用，可点封面查看详情'),
                        duration: Duration(seconds: 2),
                      ),
                    );
                }
                focus.stop();
              },
            ),
          ),
        Positioned(
          left: 0,
          bottom: 0,
          child: IconButton(
            tooltip: playing ? '停止预览' : '播放预览',
            onPressed: () {
              if (!playing) widget.onManualStart?.call();
              focus._select(playing ? null : this, manual: !playing);
            },
            icon: DecoratedBox(
              decoration: const BoxDecoration(
                color: Colors.black54,
                shape: BoxShape.circle,
              ),
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: Icon(
                  playing
                      ? Icons.pause_rounded
                      : Icons.motion_photos_on_outlined,
                  size: 17,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ),
      ],
    );
    return widget.hover
        ? MouseRegion(
            onEnter: (_) => enter(),
            onExit: (_) => leave(),
            child: overlay,
          )
        : overlay;
  }
}

class ClipPreview extends StatefulWidget {
  const ClipPreview(
    this.url, {
    required this.page,
    this.manual = false,
    this.recover,
    this.onFinished,
    this.onError,
    super.key,
  });
  final bool manual;
  final Future<PreviewSource?> Function()? recover;
  final VoidCallback? onFinished, onError;
  final String page;
  final String url;
  @override
  State<ClipPreview> createState() => _ClipPreviewState();
}

class _ClipPreviewState extends State<ClipPreview> {
  PlaybackController? controller;
  HttpClient? client;
  Timer? cutoff;
  bool ready = false, retried = false;
  @override
  void initState() {
    super.initState();
    start();
  }

  Future<void> start([PreviewSource? replacement]) async {
    final url = replacement?.url ?? widget.url;
    final page = replacement?.page ?? widget.page;
    final sample = replacement?.sample ?? false;
    final expired = widget.recover != null && phClipExpired(url);
    File? cached;
    if (!sample && url.isNotEmpty && !privateMode && PreviewFiles.dir != null) {
      final http = client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 2);
      try {
        cached =
            await PreviewFiles.load(
              url,
              page,
              http,
              cacheOnly: widget.manual || expired,
            ).timeout(
              Duration(milliseconds: widget.manual ? 150 : 1800),
              onTimeout: () => null,
            );
      } catch (_) {
        /* Fall back to native streaming. */
      } finally {
        http.close(force: true);
        client = null;
      }
    }
    while (mounted) {
      if (cached == null && (url.isEmpty || expired)) {
        await failed();
        return;
      }
      final options = VideoPlayerOptions(mixWithOthers: true);
      final video = controller = cached != null
          ? PlaybackController.file(cached, videoPlayerOptions: options)
          : PlaybackController(
              Uri.parse(url),
              httpHeaders: mediaHeaders(page, url),
              videoPlayerOptions: options,
            );
      try {
        await video.initialize().timeout(const Duration(seconds: 9));
        if (!mounted) return;
        if (!video.lengthKnown)
          video.watchLength(host.durations(video.dataSource));
        await video.setVolume(number("volume", 0) / 100);
        if (!mounted) return;
        await video.setLooping(!sample);
        if (!mounted) return;
        await video.play();
        if (mounted) {
          video.addListener(checkError);
          setState(() => ready = true);
          final length = number("length", 0);
          final seconds = sample && (length == 0 || length > 8) ? 8 : length;
          if (seconds > 0) {
            cutoff = Timer(Duration(seconds: seconds), () {
              if (mounted) {
                video.pause();
                setState(() => ready = false);
                widget.onFinished?.call();
              }
            });
          }
        }
        return;
      } catch (_) {
        if (!mounted) return;
        controller = null;
        await video.dispose();
        if (cached == null) {
          if (mounted) await failed();
          return;
        }
        try {
          await cached.delete();
        } on FileSystemException {
          /* Evicted. */
        }
        cached = null;
      }
    }
  }

  Future<void> failed() async {
    final recover = widget.recover;
    if (recover != null && !retried) {
      retried = true;
      PreviewSource? source;
      try {
        source = await recover();
      } catch (_) {
        // Network, timeout and verification failures all return to the cover.
      }
      if (!mounted) return;
      if (source != null) return start(source);
    }
    widget.onError?.call();
  }

  void checkError() {
    final video = controller;
    if (!mounted || video == null || !video.value.hasError) return;
    video.removeListener(checkError);
    cutoff?.cancel();
    controller = null;
    setState(() => ready = false);
    unawaited(video.dispose());
    unawaited(failed());
  }

  @override
  void dispose() {
    controller?.removeListener(checkError);
    cutoff?.cancel();
    client?.close(force: true);
    controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ready
      ? ColoredBox(
          color: Colors.black,
          child: Center(
            child: AspectRatio(
              aspectRatio: controller!.value.aspectRatio,
              child: VideoPlayer(controller!),
            ),
          ),
        )
      : widget.manual
      ? const Center(
          child: SizedBox.square(
            dimension: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        )
      : const SizedBox.shrink();
}
