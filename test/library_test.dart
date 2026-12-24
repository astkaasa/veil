import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil/library.dart';

void main() {
  const base = 'https://www.pornhub.com';
  final items = [
    Bookmark.parse('$base/view_video.php?viewkey=abc', 'Video A')!,
    Bookmark.parse('$base/channels/example/videos?o=mv', 'Channel B')!,
    Bookmark.parse('$base/model/example/videos?o=mr', 'Model C')!,
  ];
  test(
    'round trip preserves filters and identifies profiles across sort orders',
    () {
      final restored = Bookmark.read(jsonEncode(items));
      expect(restored.map((b) => b.kind), Kind.values);
      expect(restored[1].url, items[1].url);
      expect(
        restored[2].key,
        Bookmark.parse('$base/model/example', 'Example')!.key,
      );
      expect(Bookmark.parse('$base/models', ''), isNull);
      expect(
        Bookmark.parse('https://badpornhub.com/model/example', ''),
        isNull,
      );
    },
  );
  testWidgets('filter, search and remove saved pages', (tester) async {
    final local = [...items];
    await tester.pumpWidget(
      MaterialApp(
        home: Library(items: local, onRemove: local.remove),
      ),
    );
    await tester.tap(find.text('频道').first);
    await tester.pumpAndSettle();
    expect(find.text('Channel B'), findsOneWidget);
    expect(find.text('Video A'), findsNothing);
    await tester.tap(find.text('全部'));
    await tester.enterText(find.byType(TextField), 'model c');
    await tester.pumpAndSettle();
    expect(find.text('Model C'), findsOneWidget);
    await tester.tap(find.byTooltip('移除收藏'));
    await tester.pumpAndSettle();
    expect(local.length, 2);
  });
}
