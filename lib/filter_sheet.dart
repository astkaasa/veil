import 'package:flutter/material.dart';

import 'list_filters.dart';
import 'prefs.dart';

List<LocalFilter> get localOptions => [
  for (final item in LocalFilter.values)
    if (!privateMode || !item.usesHistory) item,
];

/// Edits stay local until Apply. Closing the sheet is always a cancellation.
class FilterSheet extends StatefulWidget {
  const FilterSheet(
    this.menu,
    this.selection, {
    required this.hasVideos,
    super.key,
  });
  final ListFilters menu;
  final Selection selection;
  final bool hasVideos;
  @override
  State<FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends State<FilterSheet> {
  late final web = Map.of(widget.selection.web);
  late final local = Set.of(widget.selection.local);

  void reset() {
    setState(() {
      web
        ..clear()
        ..addAll(widget.menu.defaults);
      local.clear();
    });
  }

  Widget group(String name, List<Widget> choices) => Padding(
    padding: const EdgeInsets.only(bottom: 18),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(name, style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 6),
        Wrap(spacing: 8, runSpacing: 4, children: choices),
      ],
    ),
  );

  Widget webChoice(String key, String? value, String text) => ChoiceChip(
    label: Text(text, maxLines: 2, overflow: TextOverflow.ellipsis),
    selected: web[key] == value,
    onSelected: (selected) => setState(() {
      final next = selected ? value : widget.menu.defaults[key];
      widget.menu.choose(web, key, next);
    }),
  );

  @override
  Widget build(BuildContext context) {
    final menu = widget.menu;
    final count = menu.changed(web).length + local.length;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .8,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 2, 8, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      count == 0 ? '筛选' : '筛选 · $count',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final key in menu.keys)
                      if (key != 'l' || web['o'] == 'al' || web['o'] == 'a')
                        group(filterNames[key]!, [
                          if (menu.defaults[key] == null)
                            webChoice(key, null, '默认'),
                          for (final e in menu.groups[key]!.entries)
                            webChoice(key, e.key, e.value),
                        ]),
                    if (widget.hasVideos)
                      group('已加载的视频', [
                        for (final item in localOptions)
                          FilterChip(
                            label: Text(item.label),
                            selected: local.contains(item),
                            onSelected: (_) =>
                                setState(() => toggleLocal(local, item)),
                          ),
                      ]),
                  ],
                ),
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
              child: Row(
                children: [
                  TextButton(
                    onPressed: count > 0 ? reset : null,
                    child: const Text('重置'),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: FilledButton(
                      onPressed: () =>
                          Navigator.pop(context, (web: web, local: local)),
                      child: const Text('应用'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class ActiveFilters extends StatelessWidget {
  const ActiveFilters(
    this.menu,
    this.selection,
    this.onChanged, {
    required this.showLocal,
    super.key,
  });
  final bool showLocal;
  final ListFilters menu;
  final Selection selection;
  final ValueChanged<Selection> onChanged;
  @override
  Widget build(BuildContext context) {
    Widget chip(String label, VoidCallback remove) => Padding(
      padding: const EdgeInsets.only(right: 6),
      child: InputChip(
        label: Text(label),
        selected: true,
        showCheckmark: false,
        onPressed: remove,
        onDeleted: remove,
        deleteButtonTooltipMessage: '移除$label',
      ),
    );
    return Row(
      children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.only(left: 14),
            child: Row(
              children: [
                for (final key in menu.changed(selection.web))
                  chip(
                    '${filterNames[key]} · ${menu.label(key, selection.web[key])}',
                    () {
                      final web = Map.of(selection.web);
                      menu.choose(web, key, menu.defaults[key]);
                      onChanged((web: web, local: selection.local));
                    },
                  ),
                if (showLocal)
                  for (final rule in selection.local)
                    chip(
                      rule.label,
                      () => onChanged((
                        web: selection.web,
                        local: Set.of(selection.local)..remove(rule),
                      )),
                    ),
              ],
            ),
          ),
        ),
        TextButton(
          onPressed: () =>
              onChanged((web: menu.defaults, local: <LocalFilter>{})),
          child: const Text('重置'),
        ),
      ],
    );
  }
}
