import 'dart:convert';

import 'package:flutter/material.dart';

import 'catalog.dart';
import 'source_filter.dart';

enum Kind {
  video('视频', Icons.play_circle_outline),
  channel('频道', Icons.live_tv),
  model('模特', Icons.person_outline);

  const Kind(this.label, this.icon);
  final String label;
  final IconData icon;
}

class Bookmark {
  const Bookmark(this.key, this.url, this.title, this.kind, [this.folder = '']);
  final String folder;
  Bookmark inFolder(String value) => Bookmark(key, url, title, kind, value);
  final String key, url, title;
  final Kind kind;

  int get source => key.startsWith('missav/') ? 1 : 0;
  String get label => source == 1 && kind == Kind.model ? '演员' : kind.label;

  static Bookmark? parse(String url, String title) {
    final uri = Uri.tryParse(url);
    if (uri == null || siteOf(uri) < 0) return null;
    if (siteOf(uri) == 1) {
      final parts = missavParts(uri);
      if (parts.isEmpty) return null;
      final slug = parts.last.toLowerCase();
      final name = title.trim().isEmpty ? parts.last : title.trim();
      if (parts.length == 2 &&
          parts.first == 'actresses' &&
          !slug.contains('/')) {
        return Bookmark('missav/actress/$slug', url, name, Kind.model);
      }
      if (parts.length != 1 ||
          !RegExp(r'^[a-z0-9_]+(?:-[a-z0-9_]+)*$').hasMatch(slug) ||
          !(slug.contains('-') || slug.contains(RegExp('[0-9]'))) ||
          {
            'today-hot',
            'weekly-hot',
            'monthly-hot',
            'release-date',
            'new-release',
            'uncensored-leak',
            'english-subtitle',
            'chinese-subtitle',
            'forgot-password',
            'sign-in',
            'sign-up',
          }.contains(slug)) {
        return null;
      }
      return Bookmark('missav/video/$slug', url, name, Kind.video);
    }
    final path = uri.pathSegments;
    if (path.isEmpty) return null;
    final name = title.trim().isEmpty ? uri.path : title.trim();
    if (path.first == 'view_video.php') {
      final id = uri.queryParameters['viewkey'];
      if (id == null || id.isEmpty) return null;
      return Bookmark('video/$id', url, name, Kind.video);
    }
    if (path.length < 2 || path[1].isEmpty) return null;
    final kind = switch (path.first) {
      'channels' || 'channel' => Kind.channel,
      'model' || 'pornstar' => Kind.model,
      _ => null,
    };
    return kind == null
        ? null
        : Bookmark('${path.first}/${path[1]}', url, name, kind);
  }

  Map<String, String> toJson() => {
    'url': url,
    'title': title,
    'folder': folder,
  };
  static List<Bookmark> read(String data) {
    final known = <String>{};
    final list = jsonDecode(data) as List;
    return list
        .whereType<Map>()
        .where(
          (e) =>
              e['url'] is String &&
              e['title'] is String &&
              (e['url'] as String).length < 4096 &&
              (e['title'] as String).length < 1024,
        )
        .map(
          (e) => parse(e['url'], e['title'])?.inFolder(
            e['folder'] is String && e['folder'].length <= 32
                ? e['folder']
                : '',
          ),
        )
        .whereType<Bookmark>()
        .where((b) => known.add(b.key))
        .toList();
  }
}

class Library extends StatefulWidget {
  const Library({
    super.key,
    required this.items,
    required this.onRemove,
    this.onChange,
    this.onOpen,
    this.onForward,
  });
  final ValueChanged<String>? onOpen;
  final VoidCallback? onForward;
  final VoidCallback? onChange;
  final List<Bookmark> items;
  final ValueChanged<Bookmark> onRemove;
  @override
  State<Library> createState() => LibraryState();
}

class LibraryState extends State<Library> with LocalList<Library> {
  bool managing = false;
  void stopManaging() {
    if (managing) {
      setState(() {
        managing = false;
        selected.clear();
      });
    }
  }

  @override
  bool handleBack() {
    if (!managing) return super.handleBack();
    stopManaging();
    return true;
  }

  void remove(Bookmark b) {
    final at = widget.items.indexOf(b);
    final oldFolder = folder;
    setState(() {
      widget.onRemove(b);
      if (!widget.items.any((e) => e.folder == folder)) folder = null;
    });
    undo('已移除收藏', () {
      if (widget.items.any((e) => e.key == b.key)) return;
      setState(() {
        widget.items.insert(at.clamp(0, widget.items.length), b);
        if (folder == null && (source < 0 || source == b.source)) {
          folder = oldFolder;
        }
      });
      widget.onChange?.call();
    });
  }

  final selected = <String>{};
  String? folder;
  void commit() {
    widget.onChange?.call();
    setState(() {
      managing = false;
      selected.clear();
    });
  }

  Future<void> move() async {
    String text = '';
    final dest = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('移动到收藏夹'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                maxLength: 32,
                decoration: const InputDecoration(hintText: '新建收藏夹'),
                onChanged: (s) => text = s.trim(),
                onSubmitted: (s) {
                  if (s.trim().isNotEmpty) Navigator.pop(c, s.trim());
                },
              ),
              for (final f in {'', ...widget.items.map((b) => b.folder)})
                ListTile(
                  leading: const Icon(Icons.folder_outlined),
                  title: Text(f.isEmpty ? '未分组' : f),
                  onTap: () => Navigator.pop(c, f),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (text.isNotEmpty) Navigator.pop(c, text);
            },
            child: const Text('新建并移动'),
          ),
        ],
      ),
    );
    if (dest == null || !mounted) return;
    for (int i = 0; i < widget.items.length; i++) {
      final b = widget.items[i];
      if (selected.contains(b.key)) widget.items[i] = b.inFolder(dest);
    }
    folder = dest;
    commit();
  }

  Future<void> removeMany() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('移除 ${selected.length} 条收藏？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    widget.items.removeWhere((b) => selected.contains(b.key));
    folder = null;
    commit();
  }

  Future<void> files(String action) async {
    String msg;
    try {
      if (action == 'export') {
        final data = jsonEncode(widget.items);
        if (utf8.encode(data).length > 4194304) throw const FormatException();
        if (await host.bookmarks(data) == null) return;
        msg = '已导出收藏，文件为明文，请妥善保管';
      } else {
        final data = await host.bookmarks();
        if (!mounted || data == null) return;
        final entries = Bookmark.read(data);
        final known = widget.items.map((e) => e.key).toSet();
        final count = widget.items.length;
        widget.items.addAll(entries.where((e) => known.add(e.key)));
        folder = null;
        commit();
        msg = '新增 ${widget.items.length - count} 条，已跳过重复或无效链接';
      }
    } catch (_) {
      msg = '请选择有效的 Veil 收藏 JSON 文件（最大 4 MB）';
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  void select(Bookmark b) => setState(() {
    managing = true;
    if (!selected.add(b.key)) selected.remove(b.key);
  });
  Kind? kind;

  @override
  Widget build(BuildContext context) {
    if (selected.isNotEmpty) {
      selected.retainAll(widget.items.map((b) => b.key).toSet());
    }
    final q = query;
    final available = widget.items.where(
      (b) => source < 0 || source == b.source,
    );
    final folders = <String?>{
      null,
      '',
      ...available.map((e) => e.folder),
    }.toList();
    if (!folders.contains(folder)) folder = null;
    final categories = <Kind?>[
      null,
      Kind.video,
      if (source != 1) Kind.channel,
      Kind.model,
    ];
    final shown = available
        .where(
          (b) =>
              (folder == null || folder == b.folder) &&
              (kind == null || kind == b.kind) &&
              (q.isEmpty ||
                  b.title.toLowerCase().contains(q) ||
                  b.url.toLowerCase().contains(q)),
        )
        .toList();
    return Scaffold(
      appBar: !managing
          ? AppBar(
              automaticallyImplyLeading: widget.onOpen == null,
              title: folders.length <= 2
                  ? const Text('个人收藏')
                  : PopupMenuButton<int>(
                      tooltip: '切换收藏夹',
                      position: PopupMenuPosition.under,
                      onSelected: (i) {
                        setState(() => folder = folders[i]);
                        top();
                      },
                      itemBuilder: (_) => [
                        for (final (i, f) in folders.indexed)
                          CheckedPopupMenuItem<int>(
                            checked: f == folder,
                            value: i,
                            child: Text(
                              f == null
                                  ? '所有收藏夹'
                                  : f.isEmpty
                                  ? '未分组'
                                  : f,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              folder == null
                                  ? '个人收藏'
                                  : folder!.isEmpty
                                  ? '未分组'
                                  : folder!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const Icon(Icons.keyboard_arrow_down_rounded),
                        ],
                      ),
                    ),
              actions: [
                if (widget.onForward != null)
                  IconButton(
                    tooltip: '前进',
                    onPressed: widget.onForward,
                    icon: const Icon(Icons.arrow_forward_rounded),
                  ),
                IconButton(
                  tooltip: '批量管理',
                  onPressed: shown.isEmpty
                      ? null
                      : () => setState(() => managing = true),
                  icon: const Icon(Icons.checklist),
                ),
                PopupMenuButton<String>(
                  onSelected: files,
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'import', child: Text('导入收藏')),
                    PopupMenuItem(value: 'export', child: Text('导出明文 JSON')),
                  ],
                ),
              ],
            )
          : AppBar(
              leading: IconButton(
                icon: const Icon(Icons.close),
                onPressed: stopManaging,
              ),
              title: Text('已选 ${selected.length}'),
              actions: [
                IconButton(
                  tooltip: '全选筛选结果',
                  icon: const Icon(Icons.select_all),
                  onPressed: () => setState(() {
                    if (selected.length == shown.length) {
                      selected.clear();
                    } else {
                      selected.addAll(shown.map((e) => e.key));
                    }
                  }),
                ),
                IconButton(
                  tooltip: '移动到收藏夹',
                  onPressed: selected.isEmpty ? null : move,
                  icon: const Icon(Icons.drive_file_move_outline),
                ),
                IconButton(
                  tooltip: '批量移除',
                  onPressed: selected.isEmpty ? null : removeMany,
                  icon: const Icon(Icons.delete_outline),
                ),
              ],
            ),
      body: SafeArea(
        child: CustomScrollView(
          controller: scroll,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SourceFilter(
                    source,
                    (v) => setState(() {
                      source = v;
                      selected.clear();
                      folder = null;
                      kind = null;
                    }),
                  ),
                  searchBox(onEdit: selected.clear),
                  CompactFilters(
                    key: ValueKey(source),
                    labels: [
                      for (final k in categories)
                        k == Kind.model && source != 0
                            ? (source == 1 ? '演员' : '模特 / 演员')
                            : k?.label ?? '全部',
                    ],
                    index: categories.indexOf(kind),
                    onTap: (i) => setState(() {
                      kind = categories[i];
                      selected.clear();
                    }),
                  ),
                ],
              ),
            ),
            if (shown.isEmpty)
              empty(
                Icons.bookmark_border,
                widget.items.isEmpty ? '暂无收藏' : '没有匹配的收藏',
                hint: widget.items.isEmpty ? '点视频、频道、模特或演员旁的书签即可收藏' : null,
              )
            else
              SliverList.builder(
                itemCount: shown.length,
                itemBuilder: (context, i) {
                  final b = shown[i];
                  return ListTile(
                    leading: !managing
                        ? Icon(
                            b.kind.icon,
                            color: Theme.of(context).colorScheme.primary,
                          )
                        : Checkbox(
                            value: selected.contains(b.key),
                            onChanged: (_) => select(b),
                          ),
                    onLongPress: () => select(b),
                    title: Text(
                      b.title,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 15,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      [
                        sourceNames[b.source],
                        b.label,
                        if (b.folder.isNotEmpty) b.folder,
                      ].join(" · "),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    onTap: () => !managing
                        ? widget.onOpen != null
                              ? widget.onOpen!(b.url)
                              : Navigator.pop(context, b.url)
                        : select(b),
                    trailing: managing
                        ? null
                        : IconButton(
                            tooltip: '移除收藏',
                            icon: const Icon(Icons.bookmark_remove_outlined),
                            onPressed: () => remove(b),
                          ),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }
}
