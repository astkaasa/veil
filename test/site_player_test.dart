import 'package:flutter_test/flutter_test.dart';
import 'package:veil/catalog.dart';

void main() {
  test('A dynamic MissAV player is distinct from trailers and ads', () {
    final p = decodePage((
      'https://missav.ws/dm13/cn/sample-code',
      '''
      <video class="player" src="blob:https://missav.ws/test"></video>
      <video class="preview" src="https://cdn.example.org/preview.mp4"></video>
      <meta property="og:video" content="https://cdn.example.org/teaser.mp4">
      <div class="thumbnail"><a href="/cn/undefined#internal"></a></div>
      <div class="thumbnail"><a href="/cn/sample-123"><video class="preview hidden" data-src="https://cdn.example.org/preview.mp4"></video></a><a class="text-secondary" href="/cn/sample-123">Example</a></div>
    ''',
    ));
    expect(p.video, isTrue);
    expect(p.sources, isEmpty);
    expect(p.entries.single.title, 'Example');
    expect(p.entries.single.clip, endsWith('preview.mp4'));
  });
  test('A declared main video wins over other media', () {
    final p = decodePage((
      'https://missav.ws/cn/example',
      '''
      <video class="player"><source src="https://cdn.example.org/main.m3u8"></video>
      <video src="https://cdn.example.org/ad.mp4"></video>
    ''',
    ));
    expect(p.sources.values.single, endsWith('main.m3u8'));
  });
}
