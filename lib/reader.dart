import 'dart:io' show Platform;
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show mapEquals, setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'adaptive.dart';
import 'cache.dart';
import 'catalog.dart';
import 'filter_sheet.dart';
import 'highlights.dart';
import 'library.dart';
import 'list_filters.dart';
import 'navigation.dart';
import 'options.dart';
import 'player.dart';
import 'prefs.dart';
import 'preview.dart';
import 'preview_links.dart';
import 'search.dart';
import 'session.dart';
import 'startup.dart';
import 'source_filter.dart';

Future<void> pushReader(
  BuildContext context,
  String url,
  Future<Catalog> Function(String) loader, {
  PageVisit? restore,
}) async {
  if (restore == null) forwardHistory.clear();
  final visit = restore ?? PageVisit(url);
  final key = url == PageVisit.historyRoute ? null : GlobalKey<ReaderState>();
  await Navigator.push(
    context,
    MaterialPageRoute<void>(
      settings: RouteSettings(arguments: key),
      builder: (_) => key == null
          ? _historyPage(loader)
          : Reader(url, key: key, loader: loader, visit: visit),
    ),
  );
  if (context.mounted) forwardHistory.returned(visit);
}

// Keep the history page underneath its detail, just like the history tab.
Widget _historyPage(Future<Catalog> Function(String) loader) => StatefulBuilder(
  builder: (context, redraw) {
    Future<void> open(String url, {PageVisit? restore}) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await pushReader(context, url, loader, restore: restore);
      if (context.mounted) redraw(() {});
    }

    void forward() {
      final visit = forwardHistory.take();
      if (visit != null) open(visit.url, restore: visit);
    }

    return DesktopButtons(
      onForward: forward,
      child: WatchHistory(
        history,
        onOpen: open,
        onForward: forwardHistory.available ? forward : null,
      ),
    );
  },
);

class Reader extends StatefulWidget {
  const Reader(
    this.url, {
    super.key,
    this.loader = fetchPage,
    this.active = true,
    this.section = 0,
    this.visit,
    this.select,
    this.isTab = false,
    this.onSearch,
  });
  final bool active, isTab;
  final ValueChanged<PageVisit>? onSearch;
  final PageVisit? visit;
  final int section;
  final void Function(int, int)? select;
  final String url;
  final Future<Catalog> Function(String) loader;
  @override
  State<Reader> createState() => ReaderState();
}

class ReaderState extends State<Reader> with WidgetsBindingObserver {
  final scroll = ScrollController();
  var movie = GlobalKey<MovieState>();
  StartupTrace startup = StartupTrace();
  bool _showTiming = false;
  Future<Map<String, String>?>? _early;
  String? _earlyUrl;

  Future<Map<String, String>?> _probe(
    String address,
    StartupTrace trace,
  ) async {
    final start = trace.now;
    try {
      return await host.resolve(address).timeout(const Duration(seconds: 28));
    } on TimeoutException {
      if (trace == startup && mounted && (_earlyUrl == address || resolving))
        host.cancel(address);
      return {'error': 'timeout'};
    } catch (_) {
      return {'error': 'engine'};
    } finally {
      trace.resolve = trace.now - start;
    }
  }

  Future<Map<String, String>?> _takeProbe(String address, StartupTrace trace) {
    final early = _early;
    _early = null;
    _earlyUrl = null;
    return early ?? _probe(address, trace);
  }

  void _cancelEarly() {
    final active = _earlyUrl;
    _earlyUrl = null;
    _early = null;
    if (active != null) host.cancel(active);
  }

  final previews = PreviewFocus();
  late PreviewLinks previewLinks;
  final paged = <String>{};
  Catalog? page;
  late String url = widget.url;
  int get site => siteOf(Uri.parse(url)) == 1 ? 1 : 0;
  int epoch = 0;
  bool busy = false, error = false, more = false, moreFailed = false;
  bool showTop = false;
  late ListFilters menu = ListFilters(
    widget.visit?.origin ?? widget.url,
    tab: widget.isTab,
  );
  late Set<LocalFilter> local = {...?widget.visit?.local};
  bool get isSearch => searchTerm(url) != null;
  bool get hasVideos =>
      isSearch ||
      page?.entries.any((e) => e.canPreview || e.time.isNotEmpty) == true;
  Selection get selection => (web: fieldsOf(Uri.parse(url)), local: local);
  bool get hasFilter =>
      local.isNotEmpty || menu.changed(selection.web).isNotEmpty;
  bool changing = false;
  bool get toolbarFilter =>
      page != null &&
      !page!.video &&
      !page!.verify &&
      !isSearch &&
      menu.groups.isEmpty &&
      bookmark == null &&
      widget.isTab &&
      (hasVideos || hasFilter);

  void saveVisit() {
    final visit = widget.visit;
    if (visit != null) {
      if (privateMode) visit.wasPrivate = true;
      visit.url = url;
      visit.origin = menu.origin.toString();
      visit.local = Set.of(local);
      final web = selection.web;
      visit.labels = {
        for (final key in menu.changed(web)) key: menu.label(key, web[key]),
      };
    }
  }

  List<TileData> results(Catalog p) {
    if (local.isEmpty) return p.entries;
    return p.entries.where((t) {
      if (local.contains(LocalFilter.preview) && !t.canPreview) return false;
      if (local.contains(LocalFilter.long) &&
          (readTime(t.time)?.inMinutes ?? 0) < 10) {
        return false;
      }
      if (!privateMode &&
          (local.contains(LocalFilter.seen) ||
              local.contains(LocalFilter.unseen))) {
        return watched.containsKey(videoKey(t.url)) ==
            local.contains(LocalFilter.seen);
      }
      return true;
    }).toList();
  }

  late int section = widget.section;
  DateTime? loaded;
  Catalog? pending;
  bool updating = false, refreshing = false;
  DateTime? retryAfter;
  final itemUrls = <String>{};
  int generation = catalogs.generation;
  @override
  void didUpdateWidget(Reader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active) {
      stop();
      cancelResolve();
      movie.currentState?.pause();
    } else if (!oldWidget.active) {
      if (privateMode) local.removeWhere((e) => e.usesHistory);
      if (generation != catalogs.generation || error || page?.verify == true) {
        load(url);
      } else {
        applyUpdate();
        checkAge();
        final p = page;
        if (p != null && p.video && sourceError == null) {
          unawaited(resolveNative(p));
        }
        schedule();
      }
    }
  }

  void checkAge() {
    if (!widget.isTab ||
        appLocked ||
        ModalRoute.of(context)?.isCurrent != true ||
        !widget.active ||
        busy ||
        updating ||
        refreshing ||
        (retryAfter?.isAfter(DateTime.now()) ?? false) ||
        pending != null ||
        loaded == null ||
        page == null ||
        DateTime.now().difference(loaded!) < catalogs.ttl) {
      return;
    }
    updateList();
  }

  Future<void> updateList() async {
    updating = true;
    retryAfter = DateTime.now().add(const Duration(minutes: 1));
    final ticket = epoch;
    try {
      final fresh = await catalogs.get(url, widget.loader, refresh: true);
      if (!mounted ||
          ticket != epoch ||
          generation != catalogs.generation ||
          fresh.verify ||
          fresh.video ||
          !keepsListSelection(url, fresh.url) ||
          fresh.entries.isEmpty) {
        return;
      }
      pending = fresh;
      applyUpdate();
    } catch (_) {
      // Keep the last usable list when offline.
    } finally {
      updating = false;
    }
  }

  void applyUpdate() {
    if (pending == null ||
        appLocked ||
        ModalRoute.of(context)?.isCurrent != true ||
        !widget.active ||
        (scroll.hasClients && scroll.offset > 1)) {
      return;
    }
    stop();
    setState(() {
      epoch++;
      page = pending;
      pending = null;
      loaded = page!.fetched;
      url = page!.url;
      indexPage(page!);
      more = moreFailed = false;
    });
    schedule();
  }

  Bookmark? get bookmark => Bookmark.parse(url, page?.title ?? '');
  bool marked(Bookmark b) => saved.any((e) => e.key == b.key);
  void toggle(Bookmark b) {
    setState(() {
      if (marked(b)) {
        saved.removeWhere((e) => e.key == b.key);
      } else {
        saved.insert(0, b);
      }
    });
    host.save('store', jsonEncode(saved));
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    scroll.addListener(moved);
    load(url);
  }

  @override
  void dispose() {
    cancelResolve();
    WidgetsBinding.instance.removeObserver(this);
    previews.dispose();
    scroll.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !appLocked) {
      checkAge();
      schedule();
      final current = page;
      if (_resumeResolve &&
          current != null &&
          widget.active &&
          ModalRoute.of(context)?.isCurrent == true) {
        _resumeResolve = false;
        unawaited(resolveNative(current));
      }
    } else {
      if (state == AppLifecycleState.paused) _cancelEarly();
      if (!host.desktop && state == AppLifecycleState.paused && resolving) {
        cancelResolve();
        _resumeResolve = true;
      }
      stop();
    }
  }

  void stop() => previews.stop();

  void moved() {
    if (!widget.active) return;
    if (showTop != (scroll.offset > 550)) {
      setState(() => showTop = scroll.offset > 550);
    }
    applyUpdate();
    stop();
    if (scroll.offset > 0 && scroll.position.extentAfter < 400 && !moreFailed) {
      append();
    }
    schedule();
  }

  void schedule() {
    if (!mounted ||
        !widget.active ||
        !autoplay ||
        page == null ||
        page!.video) {
      return;
    }
    if (host.desktop) return;
    previews.schedule(
      () =>
          mounted &&
          widget.active &&
          autoplay &&
          !appLocked &&
          ModalRoute.of(context)?.isCurrent == true &&
          host.foreground,
    );
  }

  void indexPage(Catalog p) {
    if (!p.video && !p.verify) {
      final visit = widget.visit;
      menu.update(
        p.url,
        p.filters,
        labels: visit?.url == p.url ? visit!.labels : const {},
      );
    }
    saveVisit();
    if (p.next.isNotEmpty && !sameFeed(p.url, p.next)) {
      if (Uri.parse(p.next).path == '/video') {
        p.moreVideos = Uri.parse(p.url).resolve('/video').toString();
      }
      p.next = '';
    }
    previewLinks = PreviewLinks(widget.loader);
    paged
      ..clear()
      ..add(p.url);
    itemUrls
      ..clear()
      ..addAll(p.entries.map((e) => itemIdentity(e.url)));
    if (p.next == p.url) p.next = '';
  }

  Future<Catalog> _readPage(
    String address,
    StartupTrace trace, {
    required bool refresh,
  }) async {
    if (refresh) startupMemory.evict(address);
    final detail = catalogs.get(address, widget.loader, refresh: refresh);
    if (!host.desktop &&
        widget.active &&
        host.foreground &&
        !appLocked &&
        site == 1 &&
        Bookmark.parse(address, '')?.kind == Kind.video &&
        !startupMemory.contains(address)) {
      trace.parallel = true;
      _earlyUrl = address;
      _early = _probe(address, trace);
    }
    final data = await detail;
    trace.detailReady();
    if (data.probeMs != null) {
      trace.resolve = data.probeMs;
      trace.parallel = true;
    }
    return data;
  }

  Future<void> load(
    String address, {
    bool refresh = false,
    Set<LocalFilter>? applyLocal,
  }) async {
    if (refresh && refreshing) return;
    final editing = applyLocal != null;
    final keep =
        page != null &&
        !page!.video &&
        (editing || refresh && page!.entries.isNotEmpty);
    retryAfter = null;
    cancelResolve();
    final ticket = ++epoch;
    pending = null;
    generation = catalogs.generation;
    if (!keep) loaded = null;
    sourceError = null;
    stop();
    setState(() {
      busy = !keep;
      refreshing = keep;
      changing = editing;
      error = more = moreFailed = false;
      if (!keep) {
        // A memory hit can complete before the next frame. A refreshed
        // document must still retire the previous native handle.
        if (page?.video == true) movie = GlobalKey<MovieState>();
        url = address;
        page = null;
        itemUrls.clear();
        paged.clear();
      }
    });
    try {
      final trace = startup = StartupTrace();
      final data = await _readPage(address, trace, refresh: refresh);
      if (!mounted || ticket != epoch) return;
      if (!trace.current && data.video) throw StateError('Session changed');
      if (!refresh &&
          data.video &&
          !data.verify &&
          siteOf(Uri.parse(data.url)) == 1) {
        trace.hit = data.sourceCached || startupMemory.restore(data);
      }
      if (data.url != _earlyUrl ||
          !data.video ||
          data.verify ||
          data.sources.isNotEmpty ||
          !widget.active)
        _cancelEarly();
      if (keep && !data.verify && !keepsListSelection(address, data.url)) {
        throw const FormatException();
      }
      if (keep &&
          !editing &&
          !data.verify &&
          !data.video &&
          data.entries.isEmpty) {
        throw const FormatException();
      }
      if (editing) {
        if (data.video) throw const FormatException();
        forwardHistory.clear();
        if (scroll.hasClients) scroll.jumpTo(0);
      }
      setState(() {
        if (editing) local = Set.of(applyLocal);
        page = data;
        sourceError = data.sourceIssue;
        loaded = data.fetched;
        url = data.url;
        busy = refreshing = changing = false;
        indexPage(data);
      });
      schedule();
      checkAge();
      if (widget.active &&
          data.sources.isEmpty &&
          data.video &&
          !data.verify &&
          site == 1) {
        unawaited(resolveNative(data));
      }
    } catch (_) {
      if (mounted && ticket == epoch) {
        _cancelEarly();
        setState(() {
          error = page == null;
          busy = refreshing = changing = false;
        });
        if (keep &&
            widget.active &&
            ModalRoute.of(context)?.isCurrent == true) {
          notify(editing ? '筛选失败，已保留原结果' : '刷新失败，已保留原列表');
          schedule();
        }
      }
    }
  }

  Future<void> append() async {
    final p = page;
    if (!widget.active ||
        refreshing ||
        p == null ||
        more ||
        p.next.isEmpty ||
        paged.contains(p.next)) {
      return;
    }
    final ticket = epoch;
    setState(() => more = true);
    try {
      final extra = await catalogs.get(p.next, widget.loader);
      if (!mounted || epoch != ticket) return;
      if (extra.verify ||
          extra.entries.isEmpty ||
          !keepsListSelection(p.url, extra.url)) {
        throw const FormatException();
      }
      if (!sameFeed(p.url, extra.url)) {
        setState(() {
          p.next = '';
          if (Uri.parse(extra.url).path == '/video') {
            p.moreVideos = Uri.parse(p.url).resolve('/video').toString();
          }
          more = false;
        });
        return;
      }
      setState(() {
        paged.add(p.next);
        paged.add(extra.url);
        p.entries.addAll(
          extra.entries.where((e) => itemUrls.add(itemIdentity(e.url))),
        );
        p.next = paged.contains(extra.next) ? '' : extra.next;
        more = moreFailed = false;
      });
    } catch (_) {
      if (mounted && epoch == ticket) {
        setState(() {
          more = false;
          moreFailed = true;
        });
      }
    }
  }

  void suspend() {
    stop();
    movie.currentState?.pause();
  }

  void forward() {
    final visit = forwardHistory.take();
    if (visit != null) open(visit.url, restore: visit);
  }

  Future<void> open(String? link, {PageVisit? restore}) async {
    if (!mounted || link == null || link.isEmpty || link == url) return;
    suspend();
    cancelResolve();
    if (widget.onSearch != null && searchTerm(link) != null) {
      if (restore == null) forwardHistory.clear();
      widget.onSearch!(restore ?? PageVisit(link));
      return;
    }
    await pushReader(context, link, widget.loader, restore: restore);
    if (mounted) {
      if (privateMode) {
        local.removeWhere((e) => e.usesHistory);
        saveVisit();
      }
      if (widget.isTab && generation != catalogs.generation) {
        await load(url);
        return;
      }
      applyUpdate();
      checkAge();
      final p = page;
      if (p != null && p.video && sourceError == null) {
        unawaited(resolveNative(p));
      }
      setState(() {});
      schedule();
    }
  }

  Future<void> search() async {
    suspend();
    final link = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => SiteSearch(
        site: site,
        initial: searchTerm(url) ?? '',
        titles: [for (final t in page?.entries ?? <TileData>[]) t.title],
        bookmarks: {
          if (!privateMode)
            for (int i = 0; i < 2; i++)
              i: [
                for (final b in saved)
                  if (b.source == i) b.title,
              ],
        },
      ),
    );
    if (link != null &&
        mounted &&
        isSearch &&
        widget.onSearch == null &&
        widget.select == null &&
        link != url) {
      forwardHistory.clear();
      local.clear();
      menu = ListFilters(link);
      if (scroll.hasClients) scroll.jumpTo(0);
      await load(link);
    } else {
      await open(link);
    }
    schedule();
  }

  Future<void> session() async {
    cancelResolve();
    suspend();
    final address = url;
    bool completed;
    try {
      completed = await host.verify(address);
    } on PlatformException {
      if (mounted) notify('站点窗口已关闭，请重试或检查系统 WebView');
      return;
    }
    if (!mounted || address != url) return;
    if (!completed) {
      if (host.desktop)
        notify(
          Platform.isWindows
              ? '请检查 WebView2 运行时（111 或更高版本），外部浏览器验证不会同步'
              : '请在应用内完成验证，外部浏览器验证不会同步',
        );
      return;
    }
    catalogs.clear();
    await load(address, refresh: true);
    if (mounted && host.desktop && page?.verify == true) {
      notify('站点仍要求验证，请等窗口显示站点内容后再关闭');
    }
  }

  Future<void> settings() async {
    suspend();
    final choice = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SwitchListTile(
                value: autoplay,
                title: const Text('自动预览'),
                subtitle: Text(host.desktop ? '鼠标悬停在封面时播放预览' : '停止滑动后播放一个预览片段'),
                onChanged: (v) => Navigator.pop(ctx, 'preview'),
              ),
              SwitchListTile(
                value: privateMode,
                title: const Text('无痕浏览'),
                subtitle: const Text('暂停历史、搜索记录和应用缓存'),
                onChanged: (_) => Navigator.pop(ctx, 'private'),
              ),
              for (final option in [
                if (forwardHistory.available)
                  (Icons.arrow_forward_rounded, '前进', 'forward'),
                (Icons.tune, '偏好设置 · 隐私与缓存', 'prefs'),
                if (widget.select == null) (Icons.history, '观看历史', 'watched'),
                (Icons.account_circle_outlined, '登录或手动验证', 'session'),
                (Icons.open_in_browser, '在浏览器打开', 'browser'),
                (Icons.copy, '复制链接', 'copy'),
              ])
                ListTile(
                  leading: Icon(option.$1),
                  title: Text(option.$2),
                  onTap: () => Navigator.pop(ctx, option.$3),
                ),
            ],
          ),
        ),
      ),
    );
    if (!mounted) return;
    switch (choice) {
      case 'forward':
        forward();
      case 'prefs':
        await Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const Options()),
        );
        if (mounted) {
          setState(() {
            if (privateMode) local.removeWhere((e) => e.usesHistory);
            saveVisit();
          });
        }
      case 'watched':
        await open(PageVisit.historyRoute);
      case 'preview':
        autoplay = !autoplay;
        await host.save('preview', autoplay);
      case 'session':
        await session();
      case 'copy':
        await Clipboard.setData(ClipboardData(text: url));
        if (mounted) notify('链接已复制');
      case 'private':
        setPrivateMode(!privateMode);
        setState(() {
          local.removeWhere((e) => e.usesHistory);
          saveVisit();
        });
        notify(privateMode ? '已开启无痕浏览' : '已退出无痕浏览');
      case 'browser':
        await host.browser(url);
    }
    schedule();
  }

  void notify(String text) {
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(text), duration: const Duration(seconds: 2)),
      );
  }

  Future<void> filters() async {
    if (changing) return;
    suspend();
    final result = await showModalBottomSheet<Selection>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => FilterSheet(menu, selection, hasVideos: hasVideos),
    );
    if (!mounted) return;
    if (result != null) await applySelection(result);
    schedule();
  }

  Future<void> applySelection(Selection next) async {
    if (changing) return;
    if (!mapEquals(next.web, selection.web)) {
      await load(menu.address(next.web), applyLocal: next.local);
    } else if (!setEquals(next.local, local)) {
      stop();
      forwardHistory.clear();
      if (scroll.hasClients) scroll.jumpTo(0);
      setState(() {
        local = Set.of(next.local);
        saveVisit();
      });
      schedule();
    }
  }

  void root(int i, int tab) {
    if (widget.isTab && site == i && (tab < 0 || tab == section)) {
      if (scroll.hasClients) {
        scroll.animateTo(
          0,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOut,
        );
      }
      applyUpdate();
      checkAge();
      return;
    }
    if (widget.select != null) {
      suspend();
      widget.select!(i, tab);
      return;
    }
    if (tab < 0) tab = 0;
    section = tab;
    host.save('site', i);
    menu = ListFilters(tabUrl(i, tab), tab: true);
    local.clear();
    load(tabUrl(i, tab));
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    // Modal sheets change the navigator stack, not the identity of this page.
    final back =
        widget.visit != null || ModalRoute.of(context)?.isFirst == false;
    final b = bookmark;
    return DesktopButtons(
      onForward: forward,
      child: Scaffold(
        appBar: AppBar(
          backgroundColor: Theme.of(context).scaffoldBackgroundColor,
          scrolledUnderElevation: 0,
          bottom: changing
              ? const PreferredSize(
                  preferredSize: Size.fromHeight(2),
                  child: LinearProgressIndicator(minHeight: 2),
                )
              : null,
          leading: back ? BackButton(onPressed: () => pageBack(context)) : null,
          titleSpacing: back ? 0 : 14,
          title: back
              ? Text(
                  searchTerm(url) ?? sourceNames[site],
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                  ),
                )
              : FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (int i = 0; i < 2; i++)
                        Semantics(
                          button: true,
                          selected: i == site,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: () => root(i, -1),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                vertical: 10,
                                horizontal: 5,
                              ),
                              child: Text(
                                i == 0 ? 'Pornhub' : 'MissAV',
                                maxLines: 1,
                                style: TextStyle(
                                  fontSize: site == i ? 19 : 16,
                                  color: site == i
                                      ? colors.primary
                                      : colors.onSurfaceVariant,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
          actions: [
            if (back && b != null)
              IconButton(
                tooltip: marked(b) ? '取消收藏' : '收藏',
                onPressed: () => toggle(b),
                icon: Icon(marked(b) ? Icons.bookmark : Icons.bookmark_border),
              ),
            if (toolbarFilter)
              IconButton(
                tooltip: '筛选',
                onPressed: changing ? null : filters,
                icon: Badge(
                  isLabelVisible: hasFilter,
                  child: const Icon(Icons.tune),
                ),
              ),
            if (host.desktop && !busy)
              IconButton(
                tooltip: '刷新',
                icon: const Icon(Icons.refresh),
                onPressed: () => load(url, refresh: true),
              ),
            if (page?.video != true &&
                (!host.desktop || MediaQuery.sizeOf(context).width < 500))
              IconButton(
                tooltip: columns == 2 ? '切换单列' : '切换双列',
                icon: Icon(
                  columns == 2 ? Icons.view_agenda_outlined : Icons.grid_view,
                ),
                onPressed: switchColumns,
              ),
            IconButton(
              tooltip: '搜索',
              onPressed: search,
              icon: const Icon(Icons.search),
            ),
            IconButton(
              tooltip: '更多',
              onPressed: settings,
              icon: Icon(
                privateMode ? Icons.visibility_off_outlined : Icons.more_horiz,
              ),
            ),
          ],
        ),
        floatingActionButton: showTop && !busy && scroll.hasClients
            ? FloatingActionButton.small(
                heroTag: null,
                tooltip: '返回顶部',
                onPressed: () => scroll.animateTo(
                  0,
                  duration: const Duration(milliseconds: 300),
                  curve: Curves.easeOut,
                ),
                child: const Icon(Icons.arrow_upward),
              )
            : null,
        body: SafeArea(
          top: false,
          child: busy
              ? const Center(child: CircularProgressIndicator())
              : error || page == null || page!.verify
              ? message(page?.verify == true ? '请完成站点验证' : '页面加载失败，请检查网络')
              : content(page!, back),
        ),
      ),
    );
  }

  Widget message(String label) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.cloud_off_outlined, size: 36),
        const SizedBox(height: 18),
        Text(label),
        Wrap(
          alignment: WrapAlignment.center,
          children: [
            TextButton(
              onPressed: () => load(url, refresh: true),
              child: const Text('重试'),
            ),
            TextButton(onPressed: session, child: const Text('登录或验证')),
            TextButton(
              onPressed: () => host.browser(url),
              child: const Text('浏览器打开'),
            ),
          ],
        ),
      ],
    ),
  );
  int get titleLines => [2, 1, 3][number('density', 0)];
  double get captionHeight {
    final scale = MediaQuery.textScalerOf(context);
    final height =
        scale.scale(14) * 1.35 * titleLines + scale.scale(12) * 1.4 + 12;
    return height < 48 ? 48 : height;
  }

  void switchColumns() {
    stop();
    final width =
        MediaQuery.sizeOf(context).width -
        MediaQuery.paddingOf(context).horizontal;
    double stride(int count) =>
        (width - 24 - (count - 1) * 12) / count * 9 / 16 + captionHeight + 12;
    final index = scroll.hasClients
        ? (scroll.offset / stride(columns)).floor() * columns
        : 0;
    setState(() => columns = 3 - columns);
    host.save('columns', columns);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !scroll.hasClients) return;
      scroll.jumpTo(
        ((index ~/ columns) * stride(columns)).clamp(
          0.0,
          scroll.position.maxScrollExtent,
        ),
      );
      schedule();
    });
  }

  bool resolving = false;
  int requestId = 0;
  bool _resumeResolve = false;
  String? sourceError;
  void cancelResolve() {
    _cancelEarly();
    _resumeResolve = false;
    requestId++;
    if (!resolving) return;
    resolving = false;
    host.cancel(url);
  }

  bool acceptStream(Catalog p, Map<String, String>? info) {
    if (info == null || siteOf(Uri.parse(p.url)) != 1) return false;
    final src = Uri.tryParse(info['url'] ?? '');
    if (src == null ||
        src.scheme != 'https' ||
        src.userInfo.isNotEmpty ||
        src.port != 443 ||
        !src.path.toLowerCase().endsWith('.m3u8') ||
        RegExp(
          'preview|trailer|/ads/',
          caseSensitive: false,
        ).hasMatch(src.path) ||
        (siteOf(src) != 1 &&
            src.host != 'surrit.com' &&
            !src.host.endsWith('.surrit.com'))) {
      return false;
    }
    p.agent = info['agent'];
    p.sources['自动'] = info['url']!;
    return true;
  }

  Future<void> resolveNative(Catalog p, {bool manual = false}) async {
    if ((host.desktop && !manual) ||
        resolving ||
        site != 1 ||
        !p.video ||
        p.verify ||
        p.sources.isNotEmpty) {
      return;
    }
    if (!manual &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.paused) {
      _cancelEarly();
      _resumeResolve = true;
      return;
    }
    final ticket = ++requestId;
    setState(() {
      resolving = true;
      sourceError = null;
    });
    try {
      final info = await _takeProbe(p.url, startup);
      if (!mounted || ticket != requestId || page != p) return;
      if (!startup.current) {
        sourceError = 'stale';
        return;
      }
      if (!acceptStream(p, info)) sourceError = info?['error'] ?? 'timeout';
    } finally {
      if (mounted && requestId == ticket && page == p) {
        setState(() => resolving = false);
      }
    }
  }

  // Refresh only the failed cached source. Keep the Movie mounted so that
  // fullscreen, pause intent and the seek checkpoint survive the second read.
  Future<bool> _refreshSource(Catalog p) async {
    final trace = startup;
    if (page != p || !p.sourceCached || !trace.beginRefresh()) return false;
    cancelResolve();
    final ticket = requestId;
    bool current() =>
        mounted &&
        requestId == ticket &&
        page == p &&
        trace == startup &&
        trace.current &&
        widget.active &&
        !appLocked &&
        host.foreground;
    setState(() => resolving = true);
    try {
      final data = await _readPage(p.url, trace, refresh: true);
      if (!current() ||
          data.verify ||
          !data.video ||
          data.sourceCached ||
          data.url != p.url)
        return false;
      if (data.sources.isEmpty && !host.desktop) {
        final info = await _takeProbe(data.url, trace);
        if (!current() || !acceptStream(data, info)) return false;
      }
      final source = data.sources['自动'];
      if (source == null) return false;
      p.sources['自动'] = source;
      p.agent = data.agent;
      p.sourceCached = false;
      return true;
    } catch (_) {
      return false;
    } finally {
      if (requestId == ticket) {
        _cancelEarly();
        if (mounted) setState(() => resolving = false);
      }
    }
  }

  Future<void> sitePlayer() async {
    final p = page;
    cancelResolve();
    suspend();
    if (p == null) return;
    final ticket = requestId;
    startupMemory.clear();
    final visit = StartupTrace();
    setState(() {
      startup = visit;
      sourceError = null;
    });
    Map<String, String>? info;
    try {
      info = await host.sitePlayer(url);
    } on PlatformException {
      info = {'error': 'engine'};
    }
    if (!mounted || ticket != requestId || page != p) return;
    if (!visit.current || visit != startup) return;
    // A manual visit can renew credentials without changing the media URL.
    // Keep retries explicit so closing the window cannot trigger a loop.
    final current = movie.currentState;
    if (host.desktop &&
        current != null &&
        (current.failed || current.video?.value.hasError == true) &&
        (info?['agent'] == null || info?['agent'] == p.agent) &&
        info?['url'] == current.video?.dataSource) {
      if (host.mediaSession(site)) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('播放源未变化，可使用当前站点会话重试'),
            action: SnackBarAction(
              label: '重试',
              onPressed: () {
                if (mounted &&
                    ticket == requestId &&
                    page == p &&
                    movie.currentState == current) {
                  unawaited(
                    current.load(current.quality, current.resumePosition),
                  );
                }
              },
            ),
          ),
        );
      } else {
        notify(
          current.accessDenied ? '此视频需要站点会话，请在站点播放器中观看' : '播放源未变化，请刷新播放源后重试',
        );
      }
      return;
    }
    if (!acceptStream(p, info)) {
      if (info?['error'] == 'webview') {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              Platform.isWindows
                  ? '无法打开内置窗口，请安装或更新 WebView2（111 及以上）'
                  : '无法打开内置站点窗口，请检查系统 WebView',
            ),
            action: SnackBarAction(
              label: '浏览器打开',
              onPressed: () => host.browser(p.url),
            ),
          ),
        );
        return;
      }
      if (info?['error'] == 'engine') {
        notify('站点窗口异常关闭，请重新打开');
      }
      if (site == 1 && (host.desktop || info?['error'] != null)) {
        setState(() => sourceError = info?['error'] ?? 'missing');
        if (p.sources.isNotEmpty)
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('未检测到可切换的原生视频源')));
      }
      return;
    }
    setState(() {});
    p.sourceCached = false;
    if (current != null) {
      await current.load('自动', current.resumePosition);
    }
  }

  String get sourceStatus => switch (sourceError) {
    'stale' => '会话已更新，请重新获取播放源',
    'verify' => '请先完成站点验证',
    'network' => '页面加载失败，请检查网络',
    'timeout' => '获取超时，可在站点播放后点「切换原生播放」',
    'missing' => '未检测到正片源，请先在站点播放器中播放',
    'engine' => host.desktop ? '站点窗口加载失败，请重试或在浏览器打开' : '请检查 Android 系统 WebView',
    _ => host.desktop ? '在站点播放后关闭窗口，将尝试切换原生播放' : '可在站点播放后点「切换原生播放」',
  };
  Widget content(Catalog p, bool back) {
    final b = bookmark;
    final canFilter =
        !p.video && (menu.groups.isNotEmpty || hasVideos || hasFilter);
    final showHeader =
        back || p.video || b != null || (canFilter && !toolbarFilter);
    final showWeb = menu.changed(selection.web).isNotEmpty;
    final items = results(p);
    final markedKeys = saved.map((b) => b.key).toSet();
    final header = <Widget>[
      if (p.video)
        SliverToBoxAdapter(
          child: p.sources.isEmpty
              ? AspectRatio(
                  aspectRatio: 16 / 9,
                  child: ColoredBox(
                    color: Colors.black,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (p.poster.isNotEmpty)
                          Cover(p.poster, p.url, key: ValueKey(p.poster)),
                        Center(
                          child: SingleChildScrollView(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (site == 1 &&
                                    (host.desktop || sourceError != null))
                                  ColoredBox(
                                    color: Colors.black54,
                                    child: Text(
                                      sourceStatus,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                if (site == 1)
                                  FilledButton.icon(
                                    onPressed: resolving
                                        ? null
                                        : sourceError == 'verify'
                                        ? session
                                        : sourceError == 'stale'
                                        ? () => load(url, refresh: true)
                                        : () => resolveNative(p, manual: true),
                                    style: FilledButton.styleFrom(
                                      disabledForegroundColor: Colors.white,
                                      disabledBackgroundColor: Colors.black54,
                                    ),
                                    icon: resolving
                                        ? const SizedBox.square(
                                            dimension: 16,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                              color: Colors.white,
                                            ),
                                          )
                                        : const Icon(Icons.play_arrow),
                                    label: Text(
                                      resolving
                                          ? '正在获取原生播放源'
                                          : sourceError == 'verify'
                                          ? '登录或验证'
                                          : '重试原生播放',
                                    ),
                                  ),
                                TextButton(
                                  style: TextButton.styleFrom(
                                    backgroundColor: Colors.black54,
                                    foregroundColor: Colors.white,
                                  ),
                                  onPressed: sitePlayer,
                                  child: const Text('使用站点播放器'),
                                ),
                                if (host.desktop && site == 1)
                                  TextButton(
                                    onPressed: () => host.browser(url),
                                    style: TextButton.styleFrom(
                                      foregroundColor: Colors.white,
                                    ),
                                    child: const Text('在浏览器打开'),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : Movie(
                  p,
                  history,
                  key: movie,
                  startup: startup,
                  active: widget.active,
                  onPlay: previews.stop,
                  onSitePlayer: sitePlayer,
                  onRefreshSource: () => _refreshSource(p),
                  onRetry: () => load(url, refresh: true),
                ),
        ),
      if (showHeader)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 8, 12),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    p.title.isEmpty ? '浏览' : p.title,
                    maxLines: p.video ? 4 : 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 18,
                    ),
                  ),
                ),
                if (p.video)
                  IconButton(
                    tooltip: '播放耗时',
                    icon: const Icon(Icons.timer_outlined),
                    isSelected: _showTiming,
                    onPressed: () => setState(() => _showTiming = !_showTiming),
                  ),
                if (!back && b != null)
                  IconButton(
                    tooltip: marked(b) ? '取消收藏' : '收藏',
                    onPressed: () => toggle(b),
                    icon: Icon(
                      marked(b) ? Icons.bookmark : Icons.bookmark_outline,
                    ),
                  ),
                if (isSearch && !showWeb && local.isNotEmpty)
                  TextButton(
                    onPressed: changing
                        ? null
                        : () => applySelection((
                            web: selection.web,
                            local: <LocalFilter>{},
                          )),
                    child: const Text('重置'),
                  ),
                if (canFilter)
                  TextButton.icon(
                    icon: const Icon(Icons.tune, size: 18),
                    label: const Text('筛选'),
                    onPressed: changing ? null : filters,
                  ),
              ],
            ),
          ),
        ),
      if (p.video && _showTiming)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('播放耗时', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                StreamBuilder<int>(
                  stream:
                      Stream.periodic(
                        const Duration(milliseconds: 500),
                        (i) => i,
                      ).takeWhile(
                        (_) =>
                            resolving ||
                            startup.attempts.lastOrNull?.measuring == true,
                      ),
                  builder: (_, _) => Text(startup.report()),
                ),
                TextButton.icon(
                  icon: const Icon(Icons.copy, size: 16),
                  label: const Text('复制耗时'),
                  onPressed: () async {
                    await Clipboard.setData(
                      ClipboardData(text: startup.report()),
                    );
                    if (mounted) notify('耗时已复制');
                  },
                ),
              ],
            ),
          ),
        ),
      if (!p.video && (showWeb || !isSearch && local.isNotEmpty))
        SliverToBoxAdapter(
          child: ActiveFilters(
            menu,
            selection,
            applySelection,
            showLocal: !isSearch,
          ),
        ),
      if (isSearch)
        SliverToBoxAdapter(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                for (final rule in localOptions)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: FilterChip(
                      label: Text(rule.label),
                      selected: local.contains(rule),
                      onSelected: changing
                          ? null
                          : (_) {
                              final next = Set.of(local);
                              toggleLocal(next, rule);
                              applySelection((web: selection.web, local: next));
                            },
                    ),
                  ),
              ],
            ),
          ),
        ),
      if (items.isEmpty && p.entries.isNotEmpty)
        const SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: Text('已加载的结果中暂无匹配项')),
          ),
        ),
      if (p.profiles.isNotEmpty)
        SliverToBoxAdapter(
          child: SizedBox(
            height: 54,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                for (final e in p.profiles.entries)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ActionChip(
                      label: Text(e.value),
                      avatar: const Icon(Icons.person_outline),
                      onPressed: () => open(e.key),
                    ),
                  ),
              ],
            ),
          ),
        ),
    ];
    final related = <Widget>[
      if (p.entries.isEmpty && !p.video && isSearch)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 48),
            child: Column(
              children: [
                const Icon(Icons.search_off_rounded, size: 40),
                const SizedBox(height: 12),
                const Text('未找到相关结果'),
                TextButton(onPressed: search, child: const Text('修改搜索词')),
              ],
            ),
          ),
        )
      else if (p.entries.isEmpty && !p.video && hasFilter)
        const SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.all(28),
            child: Center(child: Text('暂无匹配结果，请调整筛选条件')),
          ),
        )
      else if (p.entries.isEmpty && !p.video)
        SliverFillRemaining(
          hasScrollBody: false,
          child: message('暂无结果或页面结构已变化'),
        ),
      SliverLayoutBuilder(
        builder: (_, constraints) {
          final available = constraints.crossAxisExtent;
          final count = p.video && host.desktop && available < 500
              ? 1
              : gridColumns(available, columns);
          final width = (available - 24 - (count - 1) * 12) / count;
          return SliverPadding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            sliver: SliverGrid.builder(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: count,
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
                mainAxisExtent: width * 9 / 16 + captionHeight,
              ),
              itemCount: items.length,
              itemBuilder: (_, i) => tile(items[i], markedKeys),
            ),
          );
        },
      ),
      if (p.moreVideos.isNotEmpty)
        SliverToBoxAdapter(
          child: Center(
            child: TextButton.icon(
              icon: const Icon(Icons.arrow_forward_rounded, size: 18),
              label: const Text('浏览全部视频'),
              onPressed: () => open(p.moreVideos),
            ),
          ),
        ),
      if (p.next.isNotEmpty)
        SliverToBoxAdapter(
          child: Center(
            child: more
                ? const CircularProgressIndicator()
                : TextButton(
                    onPressed: append,
                    child: Text(moreFailed ? '重试加载' : '加载更多'),
                  ),
          ),
        ),
    ];
    Widget list(List<Widget> slivers) => RefreshIndicator(
      onRefresh: () => load(url, refresh: true),
      child: CustomScrollView(
        controller: scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: slivers,
      ),
    );
    if (!p.video || !host.desktop) return list([...header, ...related]);
    return LayoutBuilder(
      builder: (_, box) {
        if (box.maxWidth < 900 || items.isEmpty) {
          return list([...header, ...related]);
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: CustomScrollView(primary: false, slivers: header)),
            SizedBox(
              width: (box.maxWidth * .28).clamp(280, 410),
              child: list([
                const SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(12, 4, 12, 10),
                    child: Text(
                      '相关推荐',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 17,
                      ),
                    ),
                  ),
                ),
                ...related,
              ]),
            ),
          ],
        );
      },
    );
  }

  Widget tile(TileData item, Set<String> markedKeys) {
    final c = Theme.of(context).colorScheme;
    final b = Bookmark.parse(item.url, item.title);
    final phVideo = b != null && b.source == 0 && b.kind == Kind.video;
    final related = page?.video == true;
    final isSaved = b != null && markedKeys.contains(b.key);
    final seen = privateMode ? null : watched[videoKey(item.url)];
    return InkWell(
      onSecondaryTapDown: !host.desktop
          ? null
          : (d) {
              stop();
              cardMenu(
                context,
                d.globalPosition,
                url: item.url,
                open: () => open(item.url),
                toggle: b == null ? null : () => toggle(b),
                marked: isSaved,
              );
            },
      onTap: () => open(item.url),
      borderRadius: BorderRadius.circular(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ColoredBox(
                    color: c.surfaceContainerHighest,
                    child: const Icon(Icons.play_circle_outline),
                  ),
                  if (item.cover.isNotEmpty)
                    Cover(item.cover, url, key: ValueKey(item.cover)),
                  if (item.canPreview && (!related || phVideo))
                    PreviewOverlay(
                      item,
                      url,
                      previews,
                      links: phVideo ? previewLinks : null,
                      hover: host.desktop && autoplay && !related,
                      onManualStart: related
                          ? () => movie.currentState?.pause()
                          : null,
                      key: ValueKey(item.url),
                    ),
                  if (seen != null) ...[
                    Positioned(
                      top: 6,
                      left: 6,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.black54,
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          child: Text(
                            completed(seen)
                                ? '已看完'
                                : !hasLength(seen)
                                ? '看过 ${clockText(Duration(milliseconds: seen['pos']))}'
                                : '看过 ${(progressOf(seen) * 100).round()}%',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (hasLength(seen))
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: LinearProgressIndicator(
                          value: progressOf(seen),
                          minHeight: 3,
                        ),
                      ),
                  ],
                  if (item.time.isNotEmpty)
                    Positioned(
                      right: 5,
                      bottom: 5,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.black54,
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 2,
                          ),
                          child: Text(
                            item.time,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Flexible(
                          child: Text(
                            item.title,
                            maxLines: titleLines,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 14,
                              height: 1.3,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (item.author.isNotEmpty)
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: item.profile.isEmpty
                                ? null
                                : () => open(item.profile),
                            child: Padding(
                              padding: const EdgeInsets.only(top: 3),
                              child: Text(
                                item.author,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  height: 1.3,
                                  color: c.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                if (b != null)
                  IconButton(
                    constraints: const BoxConstraints.tightFor(
                      width: 36,
                      height: 42,
                    ),
                    style: IconButton.styleFrom(
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    padding: EdgeInsets.zero,
                    tooltip: isSaved ? '取消收藏' : '收藏',
                    onPressed: () => toggle(b),
                    icon: Icon(
                      isSaved ? Icons.bookmark : Icons.bookmark_add_outlined,
                      size: 20,
                      color: isSaved ? c.primary : c.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
