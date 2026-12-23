import 'package:flutter/material.dart';

const sourceNames = ['Pornhub', 'MissAV'];

class SourceFilter extends StatelessWidget {
  const SourceFilter(
    this.value,
    this.onChanged, {
    super.key,
    this.includeAll = true,
  });
  final int value;
  final ValueChanged<int> onChanged;
  final bool includeAll;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 2, 16, 10),
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: c.surfaceContainerHighest.withValues(alpha: .55),
        borderRadius: BorderRadius.circular(15),
      ),
      child: Row(
        children: [
          for (int i = includeAll ? -1 : 0; i < sourceNames.length; i++)
            Expanded(
              child: Semantics(
                selected: value == i,
                button: true,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  decoration: BoxDecoration(
                    color: i == value ? c.surface : Colors.transparent,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Material(
                    type: MaterialType.transparency,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () {
                        if (i != value) onChanged(i);
                      },
                      child: SizedBox(
                        height: 38,
                        child: Center(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              i < 0 ? '全部来源' : sourceNames[i],
                              style: TextStyle(
                                fontSize: 14,
                                color: i == value
                                    ? c.primary
                                    : c.onSurfaceVariant,
                                fontWeight: i == value
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Shared interactions for the two local tabs. The field and scroll offset
/// belong to a tab, even when it is offstage.
mixin LocalList<T extends StatefulWidget> on State<T> {
  final field = TextEditingController();
  final scroll = ScrollController();
  String get query => field.text.trim().toLowerCase();
  int source = -1;

  void top() {
    if (scroll.hasClients) {
      scroll.animateTo(
        0,
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOut,
      );
    }
  }

  void clearQuery() {
    setState(field.clear);
    top();
  }

  bool handleBack() {
    if (field.text.isEmpty) return false;
    clearQuery();
    return true;
  }

  Widget searchBox({VoidCallback? onEdit}) {
    final c = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: TextField(
        controller: field,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        textInputAction: TextInputAction.search,
        style: const TextStyle(fontSize: 15),
        decoration: InputDecoration(
          filled: true,
          fillColor: c.surfaceContainerHighest.withValues(alpha: .42),
          hintText: '搜索标题或链接',
          isDense: true,
          prefixIcon: const Icon(Icons.search, size: 21),
          suffixIcon: field.text.isEmpty
              ? null
              : IconButton(
                  tooltip: '清除搜索',
                  icon: const Icon(Icons.clear, size: 19),
                  onPressed: () {
                    clearQuery();
                    onEdit?.call();
                  },
                ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide.none,
          ),
        ),
        onChanged: (_) => setState(() {
          onEdit?.call();
        }),
      ),
    );
  }

  Widget empty(IconData icon, String title, {String? hint}) =>
      SliverFillRemaining(
        hasScrollBody: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 38,
                color: Theme.of(context).colorScheme.outline,
              ),
              const SizedBox(height: 12),
              Text(title, style: Theme.of(context).textTheme.titleMedium),
              if (hint != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    hint,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              if (field.text.isNotEmpty)
                TextButton(onPressed: clearQuery, child: const Text('清除搜索')),
            ],
          ),
        ),
      );
  void undo(String message, VoidCallback restore) {
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          action: SnackBarAction(
            label: '撤销',
            onPressed: () {
              if (mounted) restore();
            },
          ),
        ),
      );
  }

  @override
  void dispose() {
    scroll.dispose();
    field.dispose();
    super.dispose();
  }
}

class CompactFilters extends StatelessWidget {
  const CompactFilters({
    required this.labels,
    required this.index,
    required this.onTap,
    super.key,
  });
  final List<String> labels;
  final int index;
  final ValueChanged<int> onTap;
  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
    child: Row(
      children: [
        for (int i = 0; i < labels.length; i++)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 3),
            child: ChoiceChip(
              label: Text(labels[i]),
              selected: i == index,
              showCheckmark: false,
              onSelected: (_) => onTap(i),
              side: BorderSide.none,
              shape: const StadiumBorder(),
              selectedColor: Theme.of(
                context,
              ).colorScheme.primary.withValues(alpha: .12),
              backgroundColor: Colors.transparent,
              labelPadding: const EdgeInsets.symmetric(horizontal: 3),
              labelStyle: TextStyle(
                fontSize: 13,
                fontWeight: i == index ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
      ],
    ),
  );
}
