import 'package:flutter/material.dart';

import 'catalog.dart';
import 'prefs.dart';
import 'source_filter.dart';

Uri? searchUrl(int site, String input) {
  final q = input.trim();
  if (q.isEmpty || q == '.' || q == '..') return null;
  return site == 0
      ? Uri.https('www.pornhub.com', '/video/search', {'search': q})
      : Uri(
          scheme: 'https',
          host: 'missav.ws',
          pathSegments: ['cn', 'search', q],
        );
}

String? searchTerm(String url) {
  final u = Uri.parse(url);
  final segments = u.pathSegments;
  final i = segments.indexOf('search');
  if (i < 0) return null;
  final site = siteOf(u);
  if (site < 0) return null;
  if (site == 0) return u.queryParameters['search'];
  return i + 1 < segments.length ? segments[i + 1] : null;
}

class SiteSearch extends StatefulWidget {
  const SiteSearch({
    super.key,
    required this.site,
    this.initial = '',
    this.titles = const [],
    this.bookmarks = const {},
  });
  final List<String> titles;
  final Map<int, List<String>> bookmarks;
  final String initial;
  final int site;
  @override
  State<SiteSearch> createState() => _SiteSearchState();
}

class _SiteSearchState extends State<SiteSearch> {
  late int site = widget.site;
  late final field = TextEditingController(text: widget.initial);
  final focus = FocusNode();
  @override
  void dispose() {
    focus.dispose();
    field.dispose();
    super.dispose();
  }

  void submit() {
    final link = searchUrl(site, field.text);
    if (link != null) {
      recordSearch(site, field.text);
      Navigator.pop(context, link.toString());
    }
  }

  void edit(String text) {
    setState(
      () => field.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      ),
    );
    focus.requestFocus();
  }

  void forget(String? entry) {
    if (entry == null) {
      queries.remove('$site');
    } else {
      queries['$site'] = recent(site).where((s) => s != entry).toList();
    }
    persist('queries', queries);
    setState(() {});
  }

  Iterable<String> candidates(String q) sync* {
    if (!privateMode) yield* recent(site);
    if (q.isEmpty) return;
    if (site == widget.site) yield* widget.titles;
    if (privateMode) return;
    yield* widget.bookmarks[site] ?? const [];
    for (final k in watched.keys.toList().reversed) {
      final m = watched[k];
      if (siteOf(Uri.parse(m['url'])) == site) yield m['title'];
    }
  }

  @override
  Widget build(BuildContext context) {
    final q = field.text.trim().toLowerCase();
    final seen = <String>{};
    final suggestions = candidates(q)
        .where((s) {
          final v = s.trim().toLowerCase();
          return v.isNotEmpty && v.contains(q) && seen.add(v);
        })
        .take(8)
        .toList();
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SourceFilter(
              site,
              (v) => setState(() => site = v),
              includeAll: false,
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                controller: field,
                focusNode: focus,
                onChanged: (_) => setState(() {}),
                autofocus: true,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => submit(),
                decoration: InputDecoration(
                  hintText: '搜索 ${sourceNames[site]}',
                  filled: true,
                  fillColor: Theme.of(
                    context,
                  ).colorScheme.surfaceContainerHighest.withValues(alpha: .55),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide.none,
                  ),
                  suffixIcon: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (field.text.isNotEmpty)
                        IconButton(
                          tooltip: '清除搜索',
                          icon: const Icon(Icons.clear, size: 19),
                          onPressed: () => edit(''),
                        ),
                      IconButton(
                        tooltip: '提交搜索',
                        icon: const Icon(Icons.arrow_forward),
                        onPressed: submit,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (suggestions.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 10, 10, 2),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        q.isEmpty ? '最近搜索' : '本地联想',
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                    ),
                    if (q.isEmpty)
                      TextButton(
                        onPressed: () => forget(null),
                        child: const Text('清空'),
                      ),
                  ],
                ),
              ),
              for (final s in suggestions)
                ListTile(
                  dense: true,
                  contentPadding: const EdgeInsets.only(left: 18, right: 8),
                  leading: Icon(
                    q.isEmpty ? Icons.history : Icons.search,
                    size: 19,
                  ),
                  title: Text(s, maxLines: 1, overflow: TextOverflow.ellipsis),
                  onTap: () {
                    field.text = s;
                    submit();
                  },
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (q.isEmpty)
                        IconButton(
                          tooltip: '删除此搜索记录',
                          icon: const Icon(Icons.close, size: 17),
                          onPressed: () => forget(s),
                        ),
                      IconButton(
                        tooltip: '填入搜索框',
                        icon: const Icon(Icons.north_west, size: 18),
                        onPressed: () => edit(s),
                      ),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
