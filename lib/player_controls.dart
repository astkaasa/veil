part of 'player.dart';

class _Controls extends StatefulWidget {
  final PlaybackController video;
  final MovieState owner;
  final bool expanded;
  final VoidCallback expand;
  const _Controls(
    this.video,
    this.owner,
    this.expanded,
    this.expand, {
    super.key,
  });
  @override
  State<_Controls> createState() => _ControlState();
}

class _ControlState extends State<_Controls> {
  PlaybackController get v => widget.video;
  Timer? hide, seekTimer, feedbackTimer;
  bool visible = true,
      locked = false,
      boost = false,
      wasPlaying = false,
      left = false;
  BoxFit fit = BoxFit.contain;
  String feedback = '';
  Duration? target;
  Duration anchor = Duration.zero;
  double moved = 0, levelDelta = 0;
  int get total => v.value.duration.inMilliseconds.clamp(1, 1 << 52);
  bool get playing => v.value.isPlaying;
  bool playingBefore = false;
  bool get autoPip =>
      !appLocked &&
      widget.expanded &&
      prefs['pip'] == true &&
      playing &&
      !locked;
  bool armed = false;
  void arm(bool value) {
    if (host.desktop || armed == value) return;
    armed = value;
    bridge.invokeMethod<void>('autoPip', value);
  }

  @override
  void initState() {
    super.initState();
    v.addListener(changed);
    FocusManager.instance.addEarlyKeyEventHandler(onKey);
    playingBefore = playing;
    arm(autoPip);
    schedule();
  }

  bool _showedFallback = false;
  void changed() {
    if (!mounted) return;
    if (v.seekUnavailable && !_showedFallback) {
      _showedFallback = true;
      visible = true;
      schedule();
    }
    if (playingBefore != playing) {
      playingBefore = playing;
      arm(autoPip);
      if (!playing && target == null) visible = true;
      schedule();
    }
  }

  void schedule() {
    hide?.cancel();
    if (playing && !boost && target == null) {
      hide = Timer(const Duration(seconds: 3), () {
        if (mounted) setState(() => visible = false);
      });
    }
  }

  void reveal() {
    setState(() => visible = true);
    schedule();
  }

  void banner(String message) {
    feedbackTimer?.cancel();
    setState(() => feedback = message);
    feedbackTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => feedback = '');
    });
  }

  Timer? repeatGate, volumeGate;
  Duration? jumpTarget;
  bool seeking = false;
  double tapFraction = .5;

  bool get canJump =>
      mounted &&
      host.foreground &&
      widget.owner.mounted &&
      widget.owner.widget.active &&
      widget.owner.video == v &&
      !locked &&
      !appLocked &&
      !inPip.value &&
      target == null &&
      !v.value.hasError &&
      ModalRoute.of(context)?.isCurrent == true;

  // A decoder can report the old position for several frames after a seek.
  // Accumulate against the requested position and keep only the newest request.
  void jump(int seconds) {
    if (!canJump) return;
    if (!v.lengthKnown) {
      v.deferStep(Duration(seconds: seconds));
      banner(v.seekUnavailable ? '暂不支持跳转' : '获取时长后跳转');
      reveal();
      return;
    }
    final base = jumpTarget ?? v.value.position;
    final next = Duration(
      milliseconds: (base.inMilliseconds + seconds * 1000).clamp(0, total),
    );
    if (next == base) return;
    jumpTarget = next;
    final delta = (next - base).inSeconds;
    banner('${delta > 0 ? '+' : ''}$delta 秒   ${clockText(next)}');
    reveal();
    if (!seeking) unawaited(flushJump());
  }

  Future<void> flushJump() async {
    seeking = true;
    try {
      while (canJump && jumpTarget != null) {
        final position = jumpTarget!;
        await v.seekTo(position);
        if (jumpTarget == position) break;
      }
    } catch (_) {
      jumpTarget = null;
      if (canJump) banner('跳转失败');
    } finally {
      seeking = false;
      if (mounted && jumpTarget != null) setState(() => jumpTarget = null);
    }
  }

  KeyEventResult onKey(KeyEvent event) {
    if (!mounted ||
        event is KeyUpEvent ||
        inPip.value ||
        !host.foreground ||
        FocusManager.instance.primaryFocus?.context
                ?.findAncestorWidgetOfExactType<EditableText>() !=
            null ||
        !widget.owner.widget.active ||
        locked ||
        ModalRoute.of(context)?.isCurrent != true ||
        appLocked ||
        HardwareKeyboard.instance.isAltPressed ||
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.space) {
      if (event is KeyDownEvent) toggle();
    } else if (key == LogicalKeyboardKey.keyF ||
        (widget.expanded && key == LogicalKeyboardKey.escape)) {
      if (event is KeyDownEvent) widget.expand();
    } else if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight) {
      if (event is KeyRepeatEvent && repeatGate?.isActive == true) {
        return KeyEventResult.handled;
      }
      repeatGate?.cancel();
      repeatGate = Timer(
        const Duration(milliseconds: 120),
        () => repeatGate = null,
      );
      final step = HardwareKeyboard.instance.isShiftPressed ? 30 : 10;
      jump(key == LogicalKeyboardKey.arrowRight ? step : -step);
    } else if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown) {
      if (event is KeyRepeatEvent && volumeGate?.isActive == true) {
        return KeyEventResult.handled;
      }
      volumeGate?.cancel();
      volumeGate = Timer(
        const Duration(milliseconds: 120),
        () => volumeGate = null,
      );
      final volume =
          (v.value.volume + (key == LogicalKeyboardKey.arrowUp ? 0.05 : -0.05))
              .clamp(0.0, 1.0);
      v.setVolume(volume);
      banner('音量 ${(volume * 100).round()}%');
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  void toggle() {
    if (locked) return;
    if (playing) {
      v.pause();
    } else {
      v.play();
    }
    reveal();
  }

  void fast(bool on) {
    if (locked || boost == on) return;
    boost = on;
    v.setPlaybackSpeed(on ? 2 : widget.owner.speed);
    if (on) {
      wasPlaying = playing;
      v.play();
      hide?.cancel();
    } else {
      if (!wasPlaying) v.pause();
      schedule();
    }
    setState(() {});
  }

  void start() {
    if (locked || target != null) return;
    jumpTarget = null;
    anchor = v.current;
    moved = 0;
    target = anchor;
    wasPlaying = playing;
    v.pause();
    reveal();
  }

  void preview(int ms) {
    if (locked || target == null) return;
    setState(
      () => target = Duration(
        milliseconds: ms.clamp(0, v.lengthKnown ? total : 1 << 52),
      ),
    );
    if (!v.lengthKnown) return;
    seekTimer ??= Timer(const Duration(milliseconds: 200), () {
      seekTimer = null;
      if (mounted && target != null) v.seekTo(target!);
    });
  }

  Future<void> end({bool cancel = false}) async {
    if (target == null) return;
    seekTimer?.cancel();
    seekTimer = null;
    final to = cancel ? anchor : target!;
    setState(() => target = null);
    if (!cancel || v.lengthKnown) {
      if (!v.lengthKnown) banner(v.seekUnavailable ? '暂不支持跳转' : '获取时长后跳转');
      await v.userSeek(to);
    }
    if (mounted &&
        wasPlaying &&
        (!v.lengthKnown || to < v.value.duration) &&
        !appLocked &&
        widget.owner.widget.active &&
        ModalRoute.of(context)?.isCurrent == true &&
        target == null &&
        host.foreground) {
      await v.play();
    }
    if (mounted) schedule();
  }

  Future<void> vertical(double dy, double height) async {
    levelDelta -= dy / height;
    if (!left && levelDelta.abs() < .065) return;
    final delta = levelDelta;
    levelDelta = 0;
    final result = await bridge.invokeMethod<double>(
      left ? 'brightness' : 'volume',
      delta,
    );
    if (mounted && result != null) {
      banner('${left ? "亮度" : "音量"} ${(100 * result).round()}%');
    }
  }

  Future<void> pip() async {
    if (!playing) await v.play();
    if (!mounted) return;
    inPip.value = true;
    final ok = await bridge.invokeMethod<bool>('pip');
    if (ok != true) {
      inPip.value = false;
      if (mounted) banner('此设备不支持画中画');
    }
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(onKey);
    jumpTarget = null;
    repeatGate?.cancel();
    volumeGate?.cancel();
    v.removeListener(changed);
    hide?.cancel();
    feedbackTimer?.cancel();
    seekTimer?.cancel();
    if (boost &&
        !v.value.hasError &&
        widget.owner.mounted &&
        widget.owner.video == v) {
      v.setPlaybackSpeed(widget.owner.speed);
    }
    arm(false);
    super.dispose();
  }

  Widget icon(String tip, IconData i, VoidCallback fn) => IconButton(
    tooltip: tip,
    style: IconButton.styleFrom(
      backgroundColor: Colors.black45,
      foregroundColor: Colors.white,
      minimumSize: const Size(36, 36),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
    icon: Icon(i, size: 20),
    onPressed: fn,
  );
  Widget timeline(VideoPlayerValue s, MovieState owner) => LayoutBuilder(
    builder: (c, b) {
      if (!v.lengthKnown) {
        void request(double x) {
          if (!canJump) return;
          final fraction = (x / b.maxWidth).clamp(0.0, 1.0);
          if (v.lengthKnown) {
            unawaited(v.userSeek(v.value.duration * fraction));
          } else {
            v.deferFraction(fraction);
            banner(
              v.seekUnavailable
                  ? '暂不支持跳转'
                  : '获取时长后跳至 ${(100 * fraction).round()}%',
            );
          }
          reveal();
        }

        return GestureDetector(
          key: const ValueKey('pending-timeline'),
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) => request(d.localPosition.dx),
          onHorizontalDragEnd: (d) => request(d.localPosition.dx),
          child: const SizedBox(
            height: 42,
            child: Center(child: Divider(color: Colors.white38)),
          ),
        );
      }
      void move(double x) => preview((total * x / b.maxWidth).round());
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (d) {
          start();
          move(d.localPosition.dx);
          end();
        },
        onHorizontalDragStart: (d) {
          start();
          move(d.localPosition.dx);
        },
        onHorizontalDragUpdate: (d) => move(d.localPosition.dx),
        onHorizontalDragEnd: (_) => end(),
        onHorizontalDragCancel: () => end(cancel: true),
        child: SizedBox(
          height: 42,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Positioned(
                left: 0,
                right: 0,
                top: 1,
                height: 18,
                child: CustomPaint(
                  painter: HeatGraph(
                    owner.widget.page.highlights.heat,
                    owner.fractions,
                  ),
                ),
              ),
              if (s.buffered.isNotEmpty)
                LinearProgressIndicator(
                  value: (s.buffered.last.end.inMilliseconds / total).clamp(
                    0.0,
                    1.0,
                  ),
                  backgroundColor: Colors.white24,
                  color: Colors.white54,
                ),
              LinearProgressIndicator(
                value:
                    (target ?? jumpTarget ?? s.position).inMilliseconds.clamp(
                      0,
                      total,
                    ) /
                    total,
                color: const Color(0xff43e0bd),
                backgroundColor: s.buffered.isEmpty
                    ? Colors.white38
                    : Colors.transparent,
              ),
              Align(
                alignment: Alignment(
                  (target ?? jumpTarget ?? s.position).inMilliseconds.clamp(
                            0,
                            total,
                          ) *
                          2 /
                          total -
                      1,
                  0,
                ),
                child: const CircleAvatar(
                  radius: 5,
                  backgroundColor: Colors.white,
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
  @override
  Widget build(BuildContext context) {
    final view = ValueListenableBuilder<bool>(
      valueListenable: inPip,
      builder: (_, small, __) => ValueListenableBuilder<VideoPlayerValue>(
        valueListenable: v,
        builder: (ctx, s, _) {
          final owner = widget.owner;
          if (s.hasError) {
            final useSite =
                _accessDenied(s.errorDescription) &&
                owner.widget.onSitePlayer != null;
            return owner.errorView(
              useSite
                  ? '播放源拒绝访问，点击使用站点播放器'
                  : playbackFailure(s.errorDescription),
              useSite: useSite,
              expanded: widget.expanded,
            );
          }
          owner.updateMarks(s.duration);
          final display = FittedBox(
            fit: small ? BoxFit.contain : fit,
            clipBehavior: Clip.hardEdge,
            child: SizedBox(
              width: s.size.width,
              height: s.size.height,
              child: VideoPlayer(v),
            ),
          );
          if (small) {
            return ColoredBox(
              color: Colors.black,
              child: SizedBox.expand(child: display),
            );
          }
          return LayoutBuilder(
            builder: (c, b) {
              final width = b.maxWidth, height = b.maxHeight;
              return Stack(
                fit: StackFit.expand,
                children: [
                  if (target == null)
                    display
                  else
                    Center(
                      child: Container(
                        height: height * .54,
                        width: width * .6,
                        decoration: BoxDecoration(
                          border: Border.all(color: Colors.white38),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: display,
                      ),
                    ),
                  GestureDetector(
                    key: const ValueKey('surface'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      if (visible) {
                        setState(() => visible = false);
                      } else {
                        reveal();
                      }
                    },
                    onDoubleTapDown: locked
                        ? null
                        : (d) {
                            tapFraction = d.localPosition.dx / width;
                          },
                    onDoubleTap: locked
                        ? null
                        : () {
                            if (tapFraction < .3) {
                              jump(-10);
                            } else if (tapFraction > .7) {
                              jump(10);
                            } else {
                              toggle();
                            }
                          },
                    onLongPressStart: locked ? null : (_) => fast(true),
                    onLongPressEnd: (_) => fast(false),
                    onLongPressCancel: () => fast(false),
                    onHorizontalDragStart: locked ? null : (_) => start(),
                    onHorizontalDragUpdate: locked
                        ? null
                        : (d) {
                            moved += d.delta.dx;
                            preview(
                              anchor.inMilliseconds +
                                  (moved /
                                          width *
                                          (v.lengthKnown
                                              ? total.clamp(0, 120000)
                                              : 120000))
                                      .round(),
                            );
                          },
                    onHorizontalDragEnd: (_) => end(),
                    onHorizontalDragCancel: () => end(cancel: true),
                    onVerticalDragStart: locked || host.desktop
                        ? null
                        : (d) {
                            left = d.localPosition.dx < width / 2;
                            levelDelta = 0;
                          },
                    onVerticalDragUpdate: locked || host.desktop
                        ? null
                        : (d) => vertical(d.delta.dy, height),
                  ),
                  if (target == null &&
                      !seeking &&
                      !v.confirming &&
                      s.isBuffering &&
                      playing &&
                      !s.isCompleted)
                    IgnorePointer(
                      child: Center(child: StallIndicator(s.position)),
                    ),
                  if (visible && widget.expanded)
                    Positioned(
                      left: 8,
                      top: 8,
                      child: icon(
                        locked ? '解锁' : '锁定',
                        locked ? Icons.lock : Icons.lock_open,
                        () {
                          setState(() => locked = !locked);
                          arm(autoPip);
                          schedule();
                        },
                      ),
                    ),
                  if (visible && !locked && target == null) ...[
                    Positioned(
                      top: 6,
                      right: 6,
                      child: Row(
                        children: [
                          if (widget.expanded)
                            icon('倍速与清晰度', Icons.tune, () async {
                              hide?.cancel();
                              arm(false);
                              await owner.playbackMenu(ctx);
                              if (mounted) {
                                arm(autoPip);
                                reveal();
                              }
                            }),
                          if (widget.expanded && !host.desktop)
                            icon('画中画', Icons.picture_in_picture_alt, pip),
                          if (widget.expanded)
                            icon('画面比例', Icons.aspect_ratio, () {
                              fit = switch (fit) {
                                BoxFit.contain => BoxFit.cover,
                                BoxFit.cover => BoxFit.fill,
                                _ => BoxFit.contain,
                              };
                              banner(
                                fit == BoxFit.cover
                                    ? '铺满裁切'
                                    : fit == BoxFit.fill
                                    ? '拉伸填充'
                                    : '原始比例',
                              );
                              schedule();
                            }),
                          icon(
                            '热点与时间跳转',
                            owner.marks.isEmpty
                                ? Icons.schedule
                                : Icons.local_fire_department_rounded,
                            () async {
                              hide?.cancel();
                              arm(false);
                              await owner.jumpMenu(ctx, v);
                              if (mounted) {
                                arm(autoPip);
                                reveal();
                              }
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (visible && !locked)
                    Align(
                      key: const ValueKey('timeline'),
                      alignment: Alignment.bottomCenter,
                      child: ColoredBox(
                        color: Colors.black54,
                        child: IconTheme(
                          data: const IconThemeData(color: Colors.white),
                          child: DefaultTextStyle(
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                            ),
                            child: Row(
                              children: [
                                icon(
                                  playing ? '暂停' : '播放',
                                  playing ? Icons.pause : Icons.play_arrow,
                                  toggle,
                                ),
                                Text(
                                  clockText(target ?? jumpTarget ?? s.position),
                                ),
                                const SizedBox(width: 7),
                                Expanded(child: timeline(s, owner)),
                                const SizedBox(width: 7),
                                Text(
                                  v.lengthKnown
                                      ? clockText(s.duration)
                                      : '--:--',
                                ),
                                icon(
                                  widget.expanded ? '退出全屏' : '全屏',
                                  widget.expanded
                                      ? Icons.fullscreen_exit
                                      : Icons.fullscreen,
                                  widget.expand,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (v.seekUnavailable &&
                      visible &&
                      !locked &&
                      !boost &&
                      target == null)
                    Positioned(
                      left: 8,
                      right: 8,
                      bottom: 48,
                      child: Center(
                        child: TextButton(
                          style: TextButton.styleFrom(
                            backgroundColor: Colors.black87,
                            foregroundColor: Colors.white,
                          ),
                          onPressed: () => owner.runPlayerAction(
                            owner.widget.onSitePlayer ??
                                owner.widget.onRetry ??
                                () => owner.load(owner.quality, v.current),
                          ),
                          child: Text(
                            owner.widget.onSitePlayer != null
                                ? '无法获取时长，使用站点播放器'
                                : '无法获取时长，重新加载',
                          ),
                        ),
                      ),
                    ),
                  if (owner.resumedAt != null &&
                      visible &&
                      target == null &&
                      !locked &&
                      !boost &&
                      feedback.isEmpty)
                    Positioned(
                      left: 8,
                      bottom: 48,
                      child: TextButton(
                        style: TextButton.styleFrom(
                          backgroundColor: Colors.black87,
                          foregroundColor: Colors.white,
                        ),
                        onPressed: owner.restart,
                        child: Text(
                          '已续播至 ${clockText(owner.resumedAt!)}  ·  从头播放',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ),
                  if (target != null || boost || feedback.isNotEmpty)
                    IgnorePointer(
                      child: Align(
                        alignment: const Alignment(0, -.85),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: Colors.black87,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 6,
                            ),
                            child: Text(
                              target != null
                                  ? clockText(target!)
                                  : boost
                                  ? '▶▶  2.0×'
                                  : feedback,
                              style: const TextStyle(color: Colors.white),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          );
        },
      ),
    );
    if (!host.desktop) return view;
    return MouseRegion(
      onHover: (_) {
        if (!visible) {
          reveal();
        } else {
          schedule();
        }
      },
      child: view,
    );
  }
}
