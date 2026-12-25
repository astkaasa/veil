import 'package:flutter/material.dart';

import 'catalog.dart';
import 'highlights.dart';
import 'prefs.dart';
import 'source_filter.dart';

class WatchHistory extends StatefulWidget {
  const WatchHistory(this.progress, {super.key, this.onOpen, this.onForward});
  final ValueChanged<String>? onOpen;
  final VoidCallback? onForward;
  final Map<String, int> progress;
  @override
  State<WatchHistory> createState() => HistoryState();
}

class HistoryState extends State<WatchHistory> with LocalList<WatchHistory> {
  int status = 0;
  void save() {
    persist('history', widget.progress);
    persist('watched', watched);
    setState(() {});
  }

  void remove(String k) {
    final m = watched.remove(k);
    final value = widget.progress.remove(k);
    save();
    undo('已移除记录和进度', () {
      if (watched.containsKey(k)) return;
      watched[k] = m;
      final ordered = watched.entries.toList()
        ..sort((a, b) => (a.value['date'] as int).compareTo(b.value['date']));
      watched
        ..clear()
        ..addEntries(ordered);
      if (value != null) widget.progress[k] = value;
      save();
    });
  }

  Future<void> clearVisible(List<String> keys, bool filtered) async {
    final label = source < 0 ? '全部来源' : sourceNames[source];
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(filtered ? '移除筛选结果？' : '清空$label的观看历史和进度？'),
        content: Text(
          filtered
              ? '仅移除$label中匹配的 ${keys.length} 条记录及对应进度。'
              : '将删除 ${keys.length} 条观看记录和对应进度，无法撤销。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(filtered ? '移除' : '清空'),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    ScaffoldMessenger.of(context).removeCurrentSnackBar();
    if (!filtered && source < 0) {
      watched.clear();
      widget.progress.clear();
    } else {
      for (final key in keys) {
        watched.remove(key);
        widget.progress.remove(key);
      }
    }
    save();
  }

  @override
  Widget build(BuildContext context) {
    final q = query;
    final now = DateTime.now();
    final keys = <String>[];
    final rows = <({String? key, String day})>[];
    String? last;
    for (final k in watched.keys.toList().reversed) {
      final m = watched[k];
      if (source >= 0 && siteOf(Uri.parse(m['url'])) != source) continue;
      if (status == 1 && !widget.progress.containsKey(k)) continue;
      if (status == 2 && !completed(m)) continue;
      if (q.isNotEmpty &&
          !('${m['title']} ${m['url']}').toLowerCase().contains(q)) {
        continue;
      }
      final d = DateTime.fromMillisecondsSinceEpoch(m['date']);
      final date = DateUtils.isSameDay(d, now)
          ? '今天'
          : DateUtils.isSameDay(d, DateTime(now.year, now.month, now.day - 1))
          ? '昨天'
          : d.toString().split(' ').first;
      if (last != date) rows.add((key: null, day: date));
      last = date;
      keys.add(k);
      rows.add((key: k, day: date));
    }
    final filtered = q.isNotEmpty || status != 0;
    final canClear =
        keys.isNotEmpty ||
        (!filtered && source < 0 && widget.progress.isNotEmpty);
    final page = Scaffold(
      appBar: AppBar(
        title: const Text('观看历史'),
        actions: [
          if (widget.onForward != null)
            IconButton(
              tooltip: '前进',
              onPressed: widget.onForward,
              icon: const Icon(Icons.arrow_forward_rounded),
            ),
          TextButton(
            onPressed: canClear ? () => clearVisible(keys, filtered) : null,
            child: Text(filtered ? '移除结果' : '清空'),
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
                children: [
                  SourceFilter(source, (v) => setState(() => source = v)),
                  searchBox(),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: CompactFilters(
                      labels: const ['全部', '可续播', '已看完'],
                      index: status,
                      onTap: (i) => setState(() => status = i),
                    ),
                  ),
                ],
              ),
            ),
            if (rows.isEmpty)
              empty(
                Icons.history,
                filtered ? '没有匹配的记录' : '暂无记录',
                hint: watched.isEmpty && privateMode ? '无痕浏览期间不会新增观看记录' : null,
              )
            else
              SliverList.builder(
                itemCount: rows.length,
                itemBuilder: (context, i) {
                  final row = rows[i];
                  return row.key != null
                      ? entry(row.key!)
                      : Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
                          child: Text(
                            row.day,
                            style: Theme.of(context).textTheme.labelLarge
                                ?.copyWith(
                                  color: Theme.of(context).colorScheme.primary,
                                  fontWeight: FontWeight.bold,
                                ),
                          ),
                        );
                },
              ),
          ],
        ),
      ),
    );
    // The tab shell owns back handling for all of its offstage children.
    if (ModalRoute.of(context)?.isFirst != false) return page;
    return PopScope(
      canPop: field.text.isEmpty,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) handleBack();
      },
      child: page,
    );
  }

  Widget entry(String k) {
    final m = watched[k];
    final c = Theme.of(context).colorScheme;
    final fraction = progressOf(m);
    final site = siteOf(Uri.parse(m['url']));
    final done = completed(m);
    final pos = clockText(Duration(milliseconds: m['pos']));
    final label = done
        ? '已看完'
        : widget.progress.containsKey(k)
        ? hasLength(m)
              ? '继续观看 $pos · ${(fraction * 100).round()}%'
              : '继续观看 $pos'
        : '已看 $pos';
    return ListTile(
      leading: Icon(
        done ? Icons.check_circle_outline : Icons.play_circle_outline,
        color: done ? c.outline : c.primary,
      ),
      title: Text(
        m['title'],
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${sourceNames[site]} · $label',
            style: TextStyle(fontSize: 12, color: c.onSurfaceVariant),
          ),
          if (!done && hasLength(m))
            Padding(
              padding: const EdgeInsets.only(top: 5, bottom: 4),
              child: LinearProgressIndicator(
                value: fraction,
                minHeight: 3,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
        ],
      ),
      onTap: () => widget.onOpen != null
          ? widget.onOpen!(m['url'])
          : Navigator.pop(context, m['url']),
      trailing: IconButton(
        tooltip: '移除记录',
        icon: const Icon(Icons.close, size: 19),
        onPressed: () => remove(k),
      ),
    );
  }
}
