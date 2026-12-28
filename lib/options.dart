import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'cache.dart';
import 'catalog.dart';
import 'prefs.dart';

export 'history.dart';

class PrivacyGate extends StatefulWidget {
  const PrivacyGate(this.child, {super.key, this.onUnlocked});
  final VoidCallback? onUnlocked;
  final Widget child;
  @override
  State<PrivacyGate> createState() => _Gate();
}

class _Gate extends State<PrivacyGate> with WidgetsBindingObserver {
  bool hidden = false, locked = prefs['lock'] == true;
  late bool started;
  // Android may confirm expansion before Flutter traverses
  // paused -> hidden -> inactive -> resumed. Only ignore forward steps.
  AppLifecycleState? _expandingFrom;

  void pipChange() {
    final stopped = inPip.exitedInBackground;
    final current = WidgetsBinding.instance.lifecycleState;
    _expandingFrom =
        !inPip.value && !stopped && current != AppLifecycleState.resumed
        ? current
        : null;
    _applyVisibility(
      stopped ? AppLifecycleState.paused : AppLifecycleState.resumed,
    );
  }

  @override
  void initState() {
    super.initState();
    appLocked = locked;
    started = !locked;
    inPip.addListener(pipChange);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    inPip.removeListener(pipChange);
    appLocked = false;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (inPip.value && s != AppLifecycleState.detached) return;
    final previous = _expandingFrom;
    if ((s == AppLifecycleState.hidden &&
            previous == AppLifecycleState.paused) ||
        (s == AppLifecycleState.inactive &&
            (previous == AppLifecycleState.paused ||
                previous == AppLifecycleState.hidden))) {
      _expandingFrom = s;
      return;
    }
    _expandingFrom = null;
    _applyVisibility(s);
  }

  void _applyVisibility(AppLifecycleState s) {
    if (!shieldEnabled && !hidden) return;
    setState(() {
      hidden = s != AppLifecycleState.resumed;
      if (s == AppLifecycleState.paused && prefs['lock'] == true) {
        locked = appLocked = true;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (prefs['lock'] != true) locked = appLocked = false;
    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeFocus(
          excluding: locked || hidden,
          child: !started
              ? const ColoredBox(color: Colors.black)
              : ExcludeSemantics(
                  excluding: locked || hidden,
                  child: widget.child,
                ),
        ),
        if (locked || hidden)
          Positioned.fill(
            child: BlockSemantics(
              child: Material(
                color: locked ? Colors.black : Colors.black54,
                child: BackdropFilter(
                  filter: ui.ImageFilter.blur(sigmaX: 22, sigmaY: 22),
                  child: Center(
                    child: locked
                        ? FilledButton.icon(
                            onPressed: () async {
                              final ok = await bridge.invokeMethod<bool>(
                                'unlock',
                              );
                              if (mounted && ok == true) {
                                setState(() {
                                  locked = appLocked = false;
                                  started = true;
                                });
                                widget.onUnlocked?.call();
                              }
                            },
                            icon: const Icon(Icons.fingerprint),
                            label: const Text('解锁 Veil'),
                          )
                        : const Icon(
                            Icons.visibility_off_outlined,
                            color: Colors.white,
                          ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class Options extends StatefulWidget {
  const Options({super.key});
  @override
  State<Options> createState() => _OptionsState();
}

class _OptionsState extends State<Options> {
  final sizes = <String, int>{};
  Map<String, Directory?> get dirs => {
    '列表': catalogs.folder,
    '封面': Covers.dir,
    '预览': PreviewFiles.dir,
  };
  @override
  void initState() {
    super.initState();
    measure();
  }

  int measuring = 0;
  Future<void> measure() async {
    final token = ++measuring;
    for (final e in dirs.entries) {
      int total = 0;
      try {
        if (await e.value?.exists() == true) {
          await for (final f in e.value!.list(followLinks: false)) {
            if (!mounted || token != measuring) return;
            if (f is File) total += await f.length();
          }
        }
      } on FileSystemException {
        /* May be evicted. */
      }
      if (mounted && token == measuring) setState(() => sizes[e.key] = total);
    }
  }

  Widget group(String label) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 20, 16, 6),
    child: Text(
      label,
      style: TextStyle(
        fontWeight: FontWeight.bold,
        color: Theme.of(context).colorScheme.primary,
      ),
    ),
  );
  Widget toggle(String label, String key, String sub) => SwitchListTile(
    title: Text(label),
    subtitle: Text(sub),
    value: prefs[key] == true,
    onChanged: (v) async {
      if (key == 'lock') {
        final ok = await bridge.invokeMethod<bool>('unlock');
        if (!mounted) return;
        if (ok != true) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('未验证，请检查系统生物识别或锁屏密码')));
          return;
        }
      }
      setState(() {
        if (key == 'private') {
          setPrivateMode(v);
        } else {
          change(key, v);
        }
      });
    },
  );
  Widget pick(
    String label,
    String key,
    int fallback,
    List<int> values,
    String suffix, {
    List<String>? labels,
  }) => ListTile(
    title: Text(label),
    trailing: DropdownButton<int>(
      value: number(key, fallback),
      underline: const SizedBox(),
      items: [
        for (int i = 0; i < values.length; i++)
          DropdownMenuItem(
            value: values[i],
            child: Text(labels?[i] ?? '${values[i]}$suffix'),
          ),
      ],
      onChanged: (v) async {
        if (v == null) return;
        setState(() => change(key, v));
        if (key == 'covers' || key == 'clips') {
          await Future.wait([Covers.prune(), PreviewFiles.prune()]);
          await measure();
        }
      },
    ),
  );
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('偏好设置')),
    body: SafeArea(
      child: ListView(
        children: [
          group('外观'),
          pick(
            '显示模式',
            'theme',
            0,
            [0, 1, 2, 3],
            '',
            labels: ['跟随系统', '浅色', '深色', 'AMOLED 纯黑'],
          ),
          ListTile(
            title: const Text('主题色'),
            subtitle: Wrap(
              spacing: 10,
              children: [
                for (final color in [
                  0xff008978,
                  0xff4464cb,
                  0xff9958bf,
                  0xffbd503a,
                  0xffbe4777,
                ])
                  IconButton.filled(
                    style: IconButton.styleFrom(
                      backgroundColor: Color(color),
                      foregroundColor: Colors.white,
                    ),
                    onPressed: () => setState(() => change('color', color)),
                    icon: Icon(
                      number('color', 0xff008978) == color
                          ? Icons.check
                          : Icons.circle_outlined,
                    ),
                  ),
              ],
            ),
          ),
          pick('卡片密度', 'density', 0, [0, 1, 2], '', labels: ['标准', '紧凑', '宽松']),
          group('播放与预览'),
          if (!host.desktop)
            toggle('全屏自动画中画', 'pip', 'Android 8 及以上，横屏播放时按 Home 键进入小窗'),
          pick('预览音量', 'volume', 0, [0, 10, 25, 50, 75, 100], '%'),
          pick(
            '预览时长',
            'length',
            0,
            [0, 5, 10, 15, 30],
            '',
            labels: ['循环', '5 秒', '10 秒', '15 秒', '30 秒'],
          ),
          if (!host.desktop) ...[
            group('系统'),
            ListTile(
              title: const Text('设置链接自动打开'),
              subtitle: const Text('在 Android 中选择由 Veil 打开的域名'),
              trailing: const Icon(Icons.open_in_new, size: 20),
              onTap: () => bridge.invokeMethod<void>('links'),
            ),
          ],
          group('隐私'),
          if (!host.desktop) ...[
            toggle('指纹与设备锁', 'lock', '启动和从后台返回时验证，支持系统锁屏凭据'),
            toggle('后台模糊', 'shield', '隐藏最近任务预览并禁止截图，锁定和无痕模式也会启用保护'),
          ],
          toggle(
            '无痕浏览',
            'private',
            '暂停观看与搜索记录、应用列表及媒体缓存。保留已有记录、手动收藏和站点验证会话，网站仍能看到访问。',
          ),
          ListTile(
            title: const Text('清除站点会话'),
            subtitle: const Text('退出两个站点的登录，保留本地收藏和历史'),
            trailing: const Icon(Icons.logout),
            onTap: () async {
              final confirmed = await showDialog<bool>(
                context: context,
                builder: (c) => AlertDialog(
                  title: const Text('清除两个站点的会话？'),
                  content: const Text('将删除内置浏览器的登录、验证和站点数据，下次访问可能需要重新验证。'),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: const Text('取消'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(c, true),
                      child: const Text('清除'),
                    ),
                  ],
                ),
              );
              if (confirmed != true || !context.mounted) return;
              final messenger = ScaffoldMessenger.of(context);
              try {
                await host.clearSites();
                catalogs.clear();
                await catalogs.flush();
                if (messenger.mounted)
                  messenger.showSnackBar(
                    const SnackBar(content: Text('已清除站点会话，请刷新当前页面')),
                  );
              } catch (_) {
                if (messenger.mounted)
                  messenger.showSnackBar(
                    const SnackBar(content: Text('清除失败，请关闭站点窗口后重试')),
                  );
              }
            },
          ),
          group('本地缓存'),
          pick('封面容量', 'covers', 256, [64, 128, 256, 512, 1024], ' MB'),
          pick('预览容量', 'clips', 96, [32, 64, 96, 128, 256, 512], ' MB'),
          for (final key in dirs.keys)
            ListTile(
              title: Text('$key缓存'),
              subtitle: Text(
                sizes.containsKey(key)
                    ? '${(sizes[key]! / 1048576).toStringAsFixed(2)} MB'
                    : '统计中…',
              ),
              trailing: TextButton(
                onPressed: () async {
                  if (key == '列表') {
                    catalogs.clear();
                    await catalogs.flush();
                  } else if (key == '封面') {
                    await Covers.clear();
                  } else {
                    await PreviewFiles.clear();
                  }
                  await measure();
                },
                child: const Text('清理'),
              ),
            ),
          Center(
            child: TextButton.icon(
              icon: const Icon(Icons.cleaning_services_outlined),
              label: const Text('清除全部缓存'),
              onPressed: () async {
                catalogs.clear();
                await Future.wait([
                  Covers.clear(),
                  PreviewFiles.clear(),
                  catalogs.flush(),
                ]);
                if (!mounted) return;
                await measure();
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('已清除列表、封面和预览缓存')),
                  );
                }
              },
            ),
          ),
          const SizedBox(height: 24),
        ],
      ),
    ),
  );
}
