import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import 'adaptive.dart';
import 'catalog.dart';
import 'library.dart';
import 'navigation.dart';
import 'options.dart';
import 'prefs.dart';
import 'reader.dart';
import 'session.dart';

export 'reader.dart' show Reader;
export 'session.dart';

final notices = GlobalKey<ScaffoldMessengerState>();
final nav = GlobalKey<NavigatorState>();

// Keep at most one pending intent until the app is mounted and unlocked.
class IncomingLinks extends ChangeNotifier {
  String? pending;
  void receive(String url) {
    final u = Uri.tryParse(url);
    if (u == null || siteOf(u) < 0) return;
    pending = url;
    resume();
  }

  void resume() {
    if (pending != null && !appLocked) notifyListeners();
  }
}

final incomingLinks = IncomingLinks();
Future<void> main() => startVeil(AndroidPlatform());

Future<void> startVeil(
  VeilPlatform platform, {
  Future<Catalog> Function(String) loader = fetchPage,
}) async {
  WidgetsFlutterBinding.ensureInitialized();
  host = platform;
  final data = await host.initialize();
  restoreSession(data);
  if (!host.desktop) {
    bridge.setMethodCallHandler((call) async {
      if (call.method == 'pipChanged') inPip.value = call.arguments == true;
      if (call.method == 'pipStopped') inPip.stopped();
      if (call.method == 'incoming') {
        incomingLinks.receive(call.arguments as String);
      }
    });
  }
  runApp(
    ValueListenableBuilder<int>(
      valueListenable: settingsVersion,
      builder: (_, __, ___) =>
          Veil(data['url'] ?? homes[data['site'] ?? 0], loader: loader),
    ),
  );
}

class Veil extends StatelessWidget {
  const Veil(this.url, {super.key, this.loader = fetchPage});
  final Future<Catalog> Function(String) loader;
  final String url;
  @override
  Widget build(BuildContext context) {
    ThemeData theme(Brightness b) {
      final scheme = ColorScheme.fromSeed(
        seedColor: Color(number('color', 0xff008978)),
        brightness: b,
      );
      final surface = b == Brightness.light
          ? const Color(0xfff9fbfb)
          : number('theme', 0) == 3
          ? Colors.black
          : const Color(0xff101314);
      return ThemeData(
        useMaterial3: true,
        colorScheme: scheme,
        scaffoldBackgroundColor: surface,
        appBarTheme: AppBarTheme(
          backgroundColor: surface,
          scrolledUnderElevation: 0,
          centerTitle: false,
          titleTextStyle: TextStyle(
            fontFamily: 'Roboto',
            color: scheme.onSurface,
            fontSize: 20,
            fontWeight: FontWeight.w700,
          ),
        ),
        navigationBarTheme: NavigationBarThemeData(
          elevation: 0,
          backgroundColor: surface,
          indicatorColor: Colors.transparent,
          labelTextStyle: WidgetStateProperty.resolveWith((states) {
            final selected = states.contains(WidgetState.selected);
            return TextStyle(
              color: selected ? scheme.primary : scheme.onSurfaceVariant,
              fontSize: 12,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            );
          }),
          iconTheme: WidgetStateProperty.resolveWith(
            (states) => IconThemeData(
              size: 23,
              color: states.contains(WidgetState.selected)
                  ? scheme.primary
                  : scheme.onSurfaceVariant,
            ),
          ),
        ),
        snackBarTheme: const SnackBarThemeData(
          behavior: SnackBarBehavior.floating,
        ),
        tooltipTheme: const TooltipThemeData(
          waitDuration: Duration(milliseconds: 400),
        ),
      );
    }

    return MaterialApp(
      navigatorKey: nav,
      scaffoldMessengerKey: notices,
      themeMode: [
        ThemeMode.system,
        ThemeMode.light,
        ThemeMode.dark,
        ThemeMode.dark,
      ][number('theme', 0)],
      builder: (_, child) =>
          PrivacyGate(child!, onUnlocked: incomingLinks.resume),
      title: 'Veil',
      debugShowCheckedModeBanner: false,
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      home: HomeTabs(url, loader: loader),
    );
  }
}

class HomeTabs extends StatefulWidget {
  const HomeTabs(this.start, {super.key, this.loader = fetchPage});
  final String start;
  final Future<Catalog> Function(String) loader;
  @override
  State<HomeTabs> createState() => _TabsState();
}

class _TabsState extends State<HomeTabs> {
  late int current = siteOf(Uri.parse(widget.start)) == 1 ? 4 : 0;
  final parked = List<Widget?>.filled(10, null);
  int? previous;
  final libraryKey = GlobalKey<LibraryState>();
  final historyKey = GlobalKey<HistoryState>();
  final last = [0, 0];
  final roots = List.generate(8, (_) => GlobalKey<ReaderState>());

  int? personal;
  PageVisit? search;
  var searchKey = GlobalKey<ReaderState>();

  void showSearch(PageVisit visit) {
    // Edits replace this one result page. The originating tab remains parked.
    setState(() {
      searchKey = GlobalKey<ReaderState>();
      search = visit;
    });
  }

  void closeSearch() {
    forwardHistory.returned(search!);
    setState(() => search = null);
  }

  @override
  void initState() {
    super.initState();
    forwardHistory.clear();
    incomingLinks.addListener(queueLink);
    if (incomingLinks.pending != null) {
      queueLink();
    } else if (widget.start != tabUrl(current ~/ 4, 0)) {
      incomingLinks.receive(widget.start);
    }
  }

  @override
  void dispose() {
    incomingLinks.removeListener(queueLink);
    forwardHistory.clear();
    super.dispose();
  }

  void queueLink() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || appLocked) return;
      final link = incomingLinks.pending;
      if (link == null) return;
      incomingLinks.pending = null;
      ReaderState? visible;
      Navigator.of(context).popUntil((route) {
        if (route is PopupRoute || route.settings.name == 'fullscreen') {
          return false;
        }
        final key = route.settings.arguments;
        if (key is GlobalKey<ReaderState>) {
          visible = key.currentState;
        } else if (route.isFirst && personal == null) {
          visible = searchKey.currentState ?? roots[current].currentState;
        }
        return true;
      });
      if (visible != null) {
        visible!.open(link);
      } else {
        openSaved(link);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> openSaved(String url, {PageVisit? restore}) async {
    FocusManager.instance.primaryFocus?.unfocus();
    await pushReader(context, url, widget.loader, restore: restore);
    if (mounted) setState(() {});
  }

  void forward() {
    final visit = forwardHistory.take();
    if (visit != null) openSaved(visit.url, restore: visit);
  }

  void select(int i, int tab) {
    search = null;
    FocusManager.instance.primaryFocus?.unfocus();
    forwardHistory.clear();
    if (personal == tab) {
      if (tab == 4) libraryKey.currentState?.top();
      if (tab == 5) historyKey.currentState?.top();
      return;
    }
    if (personal == 4) libraryKey.currentState?.stopManaging();
    ScaffoldMessenger.of(context).removeCurrentSnackBar();
    if (tab >= 4) {
      setState(() => personal = tab);
      return;
    }
    if (tab < 0) tab = last[i];
    last[i] = tab;
    host.save('site', i);
    setState(() {
      personal = null;
      current = i * 4 + tab;
    });
  }

  @override
  Widget build(BuildContext context) {
    final visit = search;
    final site = visit == null ? current ~/ 4 : siteOf(Uri.parse(visit.url));
    final sameSite = site == current ~/ 4;
    final index = personal == null ? current : personal! + 4;
    // Only update the outgoing and incoming tabs. Keep scroll controllers
    // and pagination alive without rebuilding every hidden list.
    for (final n in {if (previous != null) previous!, index}) {
      final active = n == index && visit == null;

      parked[n] = TickerMode(
        enabled: active,
        child: n == 8
            ? DesktopButtons(
                onForward: forward,
                child: Library(
                  key: libraryKey,
                  items: saved,
                  onOpen: openSaved,
                  onForward: forwardHistory.available ? forward : null,
                  onRemove: (b) {
                    saved.remove(b);
                    host.save('store', jsonEncode(saved));
                  },
                  onChange: () => host.save('store', jsonEncode(saved)),
                ),
              )
            : n == 9
            ? DesktopButtons(
                onForward: forward,
                child: WatchHistory(
                  history,
                  key: historyKey,
                  onOpen: openSaved,
                  onForward: forwardHistory.available ? forward : null,
                ),
              )
            : Reader(
                tabUrl(n ~/ 4, n % 4),
                key: roots[n],
                loader: widget.loader,
                active: active,
                section: n % 4,
                select: select,
                isTab: true,
                onSearch: showSearch,
              ),
      );
    }
    previous = index;
    return PopScope(
      canPop: search == null && personal == null && current % 4 == 0,
      onPopInvokedWithResult: (popped, _) {
        if (popped) return;
        if (search != null) {
          closeSearch();
          return;
        }
        if (personal == null) {
          if (current % 4 != 0) roots[current].currentState?.root(site, 0);
          return;
        }
        if (personal == 4 && libraryKey.currentState?.handleBack() == true) {
          return;
        }
        if (personal == 5 && historyKey.currentState?.handleBack() == true) {
          return;
        }
        ScaffoldMessenger.of(context).removeCurrentSnackBar();
        setState(() => personal = null);
      },
      child: AdaptiveShell(
        index: personal ?? (sameSite ? current % 4 : last[site]),
        select: (v) {
          if (search != null && sameSite && v == current % 4) {
            closeSearch();
          } else if (search == null && personal == null && v < 4) {
            roots[current].currentState?.root(site, v);
          } else {
            select(site, v);
          }
        },
        destinations: [
          const NavigationDestination(
            icon: Icon(Icons.home_outlined),
            selectedIcon: Icon(Icons.home_rounded),
            label: '首页',
          ),
          NavigationDestination(
            icon: const Icon(Icons.local_fire_department_outlined),
            selectedIcon: const Icon(Icons.local_fire_department),
            label: site == 0 ? '推荐' : '热门',
          ),
          NavigationDestination(
            icon: Icon(site == 0 ? Icons.live_tv : Icons.fiber_new_outlined),
            label: site == 0 ? '频道' : '最新',
          ),
          NavigationDestination(
            icon: const Icon(Icons.people_outline),
            selectedIcon: const Icon(Icons.people_rounded),
            label: site == 0 ? '模特' : '演员',
          ),
          const NavigationDestination(
            icon: Icon(Icons.bookmarks_outlined),
            selectedIcon: Icon(Icons.bookmarks_rounded),
            label: '收藏',
          ),
          const NavigationDestination(icon: Icon(Icons.history), label: '历史'),
        ],
        body: IndexedStack(
          index: visit == null ? index : parked.length,
          children: [
            for (final tab in parked) tab ?? const SizedBox.shrink(),
            if (visit != null)
              Reader(
                visit.url,
                key: searchKey,
                onSearch: showSearch,
                loader: widget.loader,
                visit: visit,
              ),
          ],
        ),
      ),
    );
  }
}
