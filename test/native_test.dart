import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil/catalog.dart';
import 'package:veil/main.dart';

void main() {
  test('video page, static manifest and filtering', () {
    final p = decodePage((
      'https://www.pornhub.com/view_video.php?viewkey=a',
      '''
  <h1>Example</h1><script>var item={"mediaDefinitions":[{"quality":"720","videoUrl":"https://cdn.example.org/main.m3u8?x=1"}]}</script>
  <a href="/model/jane">Jane</a>
  <div class="videoBox"><a href="/view_video.php?viewkey=b"><img alt="B" data-image="//cdn.example.org/b.jpg" data-mediabook="https://cdn.example.org/clip.webm"></a></div>
  <div class="videoBox"><a href="https://example.org/view_video.php">Offsite</a></div>''',
    ));
    expect(p.sources['720p'], 'https://cdn.example.org/main.m3u8?x=1');
    expect(p.entries.single.clip, endsWith('clip.webm'));
    expect(p.profiles.values.single, 'Jane');
    final channel = decodePage((
      'https://www.pornhub.com/channels/name',
      '<a href="/channels/name/videos?o=vi">Views</a><a rel="next" href="?page=2">Next</a>',
    ));
    expect(channel.filters.values.single, 'Views');
    expect(channel.next, endsWith('?page=2'));
  });
  test('MissAV preview, links and verification state', () {
    final p = decodePage((
      homes[1],
      '''<div class="thumbnail"><a href="/cn/v-123"><img alt="Example" data-src="https://cdn.example.org/a.jpg"><video data-src="https://cdn.example.org/a.mp4"></video></a></div>''',
    ));
    expect(p.entries.single.clip, endsWith('a.mp4'));
    expect(p.entries.single.url, 'https://missav.ws/cn/v-123');
    expect(
      decodePage((homes[1], '<title>Just a moment...</title>')).verify,
      isTrue,
    );
    expect(siteOf(Uri.parse('https://missav.ws.example.org/')), -1);
  });
  testWidgets(
    'small screen, native grid, bookmarking, paging, filtering and search',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.reset);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        bridge,
        (call) async => null,
      );
      final visits = <String>[];
      Future<Catalog> load(String url) async {
        visits.add(url);
        return Catalog(url, 'Profile')
          ..entries.add(
            TileData(
              '${homes[0]}view_video.php?viewkey=${visits.length}',
              'Movie ${visits.length}',
            ),
          )
          ..filters['${homes[0]}video?o=mr'] = 'Latest'
          ..next = visits.length == 1 ? '${homes[0]}video?page=2' : '';
      }

      await tester.pumpWidget(
        MaterialApp(home: Reader('${homes[0]}video', loader: load)),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AndroidView), findsNothing);
      expect(find.text('Movie 1'), findsOneWidget);
      await tester.tap(find.byTooltip('切换单列'));
      await tester.pumpAndSettle();
      expect(columns, 1);
      await tester.tap(find.byTooltip('切换双列'));
      await tester.pumpAndSettle();
      expect(columns, 2);
      await tester.tap(find.byTooltip('收藏').first);
      await tester.pumpAndSettle();
      expect(saved.single.title, 'Movie 1');
      await tester.tap(find.text('加载更多'));
      await tester.pumpAndSettle();
      expect(find.text('Movie 2'), findsOneWidget);
      await tester.tap(find.text('筛选'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Latest'));
      await tester.pumpAndSettle();
      expect(visits.length, 2);
      await tester.tap(find.text('应用'));
      await tester.pumpAndSettle();
      expect(Navigator.canPop(tester.element(find.byType(Reader))), isFalse);
      expect(visits.last, endsWith('o=mr'));
      await tester.tap(find.byTooltip('搜索'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'hello');
      await tester.tap(find.byTooltip('提交搜索'));
      await tester.pumpAndSettle();
      expect(visits.last, endsWith('search=hello'));
    },
  );

  testWidgets(
    'MissAV manual verification reloads and script player uses the current page',
    (tester) async {
      const url = 'https://missav.ws/cn/v-123';
      final calls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(bridge, (
        call,
      ) async {
        expect(call.arguments, url);
        calls.add(call.method);
        return call.method == 'session' ? true : null;
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Reader(
            url,
            loader: (link) async {
              if (calls.isEmpty) return Catalog(url, '')..verify = true;
              return decodePage((url, '<div id="player"></div>'));
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('登录或验证'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('使用站点播放器'));
      await tester.pumpAndSettle();
      expect(calls, ['session', 'resolve', 'sitePlayer']);
    },
  );
}
