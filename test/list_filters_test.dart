import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil/cache.dart';
import 'package:veil/catalog.dart';
import 'package:veil/filter_sheet.dart';
import 'package:veil/list_filters.dart';
import 'package:veil/main.dart';
import 'package:veil/prefs.dart';
import 'package:veil/reader.dart' show ReaderState;
import 'package:veil/search.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  setUp(() {
    catalogs.clear();
    watched.clear();
    prefs.clear();
    autoplay = false;
    messenger.setMockMethodCallHandler(bridge, (_) async => null);
  });

  test('only real list controls survive, even inside a localized page', () {
    final base = tabUrl(0, 3);
    final p = decodePage((
      base,
      '''
   <html class="language-en">
   <header><a href="?o=header">Wrong</a></header>
   <a href="?o=bad">See All</a>
   <ul class="filterListItem">
     <li><a href="https://de.pornhub.com/pornstars?performerType=amateur">Deutsch</a></li>
     <li><a data-lang="fr" href="?performerType=amateur">Français</a></li>
     <li><a href="?performerType=amateur&amp;language=fr">French</a></li>
     <li><a href="?performerType=amateur&amp;page=2">2</a></li>
     <li><a href="?o=mv&amp;performerType=amateur">Most Viewed</a></li>
     <li><a href="?hair=black&amp;performerType=amateur">Black (121)</a></li>
     <li><a href="?gender=female">Female</a></li>
     <li><a href="?performerType=pornstar">Pornstars</a></li>
     <li><a href="?o=mv">View More</a></li>
     <li><a href="?o=mr&amp;track=ad">Tracking</a></li>
     <li><a href="/channels?o=tr">Different</a></li>
   </ul></html>
   ''',
    ));
    expect(p.filters.length, 4);
    final m = ListFilters(base, tab: true)..update(base, p.filters);
    expect(m.groups['hair']!['black'], '黑色');
    final web = {...m.defaults, 'hair': 'black', 'gender': 'female', 'o': 'mv'};
    expect(Uri.parse(m.address(web)).queryParameters, web);
    m.choose(web, 'performerType', 'pornstar');
    m.choose(web, 'hair', null);
    expect(Uri.parse(m.address(web)).queryParameters, {
      'performerType': 'pornstar',
      'gender': 'female',
      'o': 'mv',
    });
    expect(m.address(m.defaults), base);
  });

  test(
    'declarative filters keep the search, drop page and carry into next links',
    () {
      final base = searchUrl(0, 'music & jazz')!.toString();
      final address = '$base&o=mr&page=3';
      final p = decodePage((
        address,
        '''
   <div class="filterMenuWrapper">
   <ul class="filterList">
   <li data-filter="p" data-value="professional">Professional</li>
   <li data-filter="t" data-value="w">Weekly</li>
   <li data-filter="o" data-value="mv">Most Viewed</li>
   <li data-filter="locale" data-value="de">German</li>
   </ul></div>
   <a rel="next" href="?page=4">Next</a>''',
      ));
      final menu = ListFilters(address)..update(address, p.filters);
      expect(menu.groups.keys, containsAll(['o', 'p', 't']));
      expect(menu.address({}), base);
      final target = Uri.parse(
        menu.address({'o': 'mv', 'p': 'professional', 't': 'w'}),
      );
      expect(target.queryParameters, {
        'search': 'music & jazz',
        'o': 'mv',
        'p': 'professional',
        't': 'w',
      });
      expect(Uri.parse(p.next).queryParameters, {
        'search': 'music & jazz',
        'o': 'mr',
        'page': '4',
      });
    },
  );

  test('channel grid and alphabetical condition follow channel sort', () {
    final url = '${tabUrl(0, 2)}?o=al';
    final p = decodePage((
      url,
      '''
     <ul class="channelGridWrapper"><li><div class="channelsWrapper">
     <a href="/channels/demo"><img src="/demo.jpg"></a><a class="usernameLink" href="/channels/demo">Example</a>
     </div></li></ul>
     <ul class="filterListItem"><li><a href="?o=al&amp;l=a">A</a></li></ul>
     <a rel="next" href="?page=2"></a>''',
    ));
    expect(p.entries.single.title, 'Example');
    expect(p.entries.single.cover, endsWith('/demo.jpg'));
    final m = ListFilters(url)..update(url, p.filters);
    expect(m.groups['l']!['a'], 'A');
    final fields = {'o': 'al', 'l': 'a'};
    m.choose(fields, 'o', 'mr');
    expect(fields, {'o': 'mr'});
  });

  test(
    'home never appends a separate feed and PH cards deduplicate by viewkey',
    () {
      final p = decodePage((
        homes[0],
        '''
    <div class="videoBox"><a href="/view_video.php?viewkey=a">one</a></div>
    <div class="videoBox"><a href="/view_video.php?ref=b&amp;viewkey=a">one again</a></div>
    <a rel="next" href="/video?page=2"></a>''',
      ));
      expect(p.entries.length, 1);
      expect(p.next, isEmpty);
      expect(p.moreVideos, '${homes[0]}video');
      final recommended = tabUrl(0, 1);
      expect(
        nextListPage(Uri.parse(recommended), '$recommended?page=2'),
        '$recommended?page=2',
      );
      expect(
        nextListPage(Uri.parse(recommended), '${homes[0]}video?page=2'),
        isEmpty,
      );
    },
  );

  test(
    'MissAV filters preserve search path, reject other hosts and language actions',
    () {
      final url = searchUrl(1, 'test')!.toString();
      final p = decodePage((
        url,
        '''
    <div class="filter-options"><a href="?sort=weekly">Weekly</a><a href="?type=sample">Sample</a>
    <a href="?lang=en">English</a><a href="https://missav.ai/cn/search/test?sort=views">An alias</a></div>
    ''',
      ));
      final m = ListFilters(url)..update(url, p.filters);
      expect(m.keys.toSet(), {'sort', 'type'});
      expect(
        m.address({'sort': 'weekly', 'type': 'sample'}),
        '$url?sort=weekly&type=sample',
      );
    },
  );

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Finder sheet(String label) =>
      find.descendant(of: find.byType(FilterSheet), matching: find.text(label));
  ReaderState reader(WidgetTester t) =>
      t.state<ReaderState>(find.byType(Reader));

  testWidgets(
    'phone applies multiple groups in place, keeps tab state across refresh and resets once',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(360, 720);
      addTearDown(t.view.reset);
      final requests = <String>[];
      final models = tabUrl(0, 3);
      Future<Catalog> loader(String url) async {
        requests.add(url);
        final p = Catalog(url, 'Demo')..persist = false;
        p.entries.add(
          TileData('${homes.first}model/demo', 'Profile ${requests.length}'),
        );
        if (url.startsWith(models)) {
          p.filters['$models&o=mv'] = 'Most Viewed';
          p.filters['$models&hair=black'] = 'Black';
        }
        return p;
      }

      await t.pumpWidget(
        MaterialApp(home: HomeTabs(homes.first, loader: loader)),
      );
      await t.pumpAndSettle();
      await tap(t, find.text('模特'));
      final original = reader(t);
      await tap(t, find.text('筛选'));
      await tap(t, sheet('观看最多'));
      await tap(t, sheet('黑色'));
      expect(requests.length, 2);
      await tap(t, sheet('应用'));
      expect(reader(t), same(original));
      expect(Navigator.canPop(original.context), isFalse);
      expect(requests.length, 3);
      final applied = requests.last;
      expect(Uri.parse(applied).queryParameters, {
        'performerType': 'amateur',
        'o': 'mv',
        'hair': 'black',
      });
      expect(find.text('发色 · 黑色'), findsOneWidget);
      await tap(t, find.text('筛选'));
      expect(
        t
            .widget<ChoiceChip>(
              find.ancestor(of: sheet('黑色'), matching: find.byType(ChoiceChip)),
            )
            .selected,
        isTrue,
      );
      await tap(t, sheet('重置'));
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(original.url, applied);
      await tap(t, find.text('推荐'));
      await tap(t, find.text('模特'));
      expect(reader(t), same(original));
      expect(original.url, applied);
      original.loaded = DateTime.now().subtract(const Duration(minutes: 16));
      await tap(t, find.text('模特'));
      expect(requests.last, applied);
      await t
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh();
      await t.pumpAndSettle();
      expect(requests.last, applied);
      await tap(t, find.text('排序 · 观看最多'));
      expect(Uri.parse(requests.last).queryParameters, {
        'performerType': 'amateur',
        'hair': 'black',
      });
      await tap(t, find.text('重置'));
      expect(original.url, models);
      expect(find.byType(ActiveFilters), findsNothing);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'local conditions intersect, include recoverable clips and have exclusive watch states',
    (t) async {
      const a = 'https://www.pornhub.com/view_video.php?viewkey=a';
      final url = searchUrl(0, 'example')!.toString();
      watched['a'] = {'title': 'A', 'duration': 1, 'pos': 0};
      int loads = 0;
      await t.pumpWidget(
        MaterialApp(
          home: Reader(
            url,
            loader: (s) async {
              loads++;
              return Catalog(s, 'Results')
                ..entries.addAll([
                  const TileData(a, 'Long', time: '11:20'),
                  const TileData('${a}b', 'Short', time: '1:00'),
                  const TileData(
                    'https://www.pornhub.com/model/demo',
                    'Profile',
                    time: '13:20',
                  ),
                ]);
            },
          ),
        ),
      );
      await t.pumpAndSettle();
      for (final name in ['有预览', '10 分钟以上', '未观看']) {
        await tap(t, find.text(name));
      }
      expect(find.text('已加载的结果中暂无匹配项'), findsOneWidget);
      await tap(t, find.text('已观看'));
      expect(find.text('Long'), findsOneWidget);
      expect(find.text('Short'), findsNothing);
      expect(find.text('Profile'), findsNothing);
      expect(reader(t).local.length, 3);
      await tap(t, find.text('重置'));
      expect(loads, 1);
      expect(find.text('Short'), findsOneWidget);
      expect(find.text('Profile'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'failed filter request leaves previous results and selection intact',
    (t) async {
      final url = tabUrl(0, 2);
      await t.pumpWidget(
        MaterialApp(
          home: Reader(
            url,
            loader: (s) async {
              if (s != url) throw const FormatException();
              return Catalog(s, 'Channels')
                ..entries.add(TileData('$s/demo', 'Existing'))
                ..filters['$s?o=tr'] = 'Trending';
            },
          ),
        ),
      );
      await t.pumpAndSettle();
      await tap(t, find.text('筛选'));
      await tap(t, sheet('热门'));
      await tap(t, sheet('应用'));
      expect(find.text('筛选失败，已保留原结果'), findsOneWidget);
      expect(find.text('Existing'), findsOneWidget);
      expect(reader(t).url, url);
      expect(reader(t).hasFilter, isFalse);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'a broad redirect cannot replace the selection or poison a retry',
    (t) async {
      final url = tabUrl(0, 2);
      var attempts = 0;
      await t.pumpWidget(
        MaterialApp(
          home: Reader(
            url,
            loader: (s) async {
              final address = s != url && attempts++ == 0 ? url : s;
              return Catalog(address, 'Channels')
                ..entries.add(TileData('$url/demo', 'Existing'))
                ..filters['$url?o=tr'] = 'Trending';
            },
          ),
        ),
      );
      await t.pumpAndSettle();
      final page = reader(t);
      final entry = page.page;
      const selection = (web: {'o': 'tr'}, local: <LocalFilter>{});
      await page.applySelection(selection);
      await t.pumpAndSettle();
      expect(page.page, same(entry));
      expect(page.hasFilter, isFalse);
      await page.applySelection(selection);
      await t.pumpAndSettle();
      expect(attempts, 2);
      expect(page.url, '$url?o=tr');
      expect(find.text('排序 · 热门'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'small screen and larger type keep Apply and Reset within reach',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 540);
      addTearDown(t.view.reset);
      final m = ListFilters(tabUrl(0, 3), tab: true);
      for (final key in filterNames.keys.take(14)) {
        m.groups[key] = {'x': '第一个选项', 'y': '第二个选项'};
      }
      await t.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 540),
              textScaler: TextScaler.linear(1.45),
            ),
            child: Material(
              child: FilterSheet(m, (
                web: {'o': 'x'},
                local: {LocalFilter.long},
              ), hasVideos: true),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      final button = sheet('应用');
      final first = t.getCenter(button);
      expect(first.dy, lessThan(540));
      await t.ensureVisible(sheet('未观看'));
      await t.pumpAndSettle();
      expect(t.getCenter(button), first);
      await tap(t, sheet('重置'));
      expect(
        t
            .widget<FilterChip>(find.widgetWithText(FilterChip, '10 分钟以上'))
            .selected,
        isFalse,
      );
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );
}
