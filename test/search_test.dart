import 'package:flutter_test/flutter_test.dart';
import 'package:veil/search.dart';

void main() {
  test('queries stay inside one parameter or path segment', () {
    const input = '测试 / ? & #';
    final ph = searchUrl(0, input)!;
    expect(ph.host, 'www.pornhub.com');
    expect(ph.queryParameters, {'search': input});
    final ma = searchUrl(1, input)!;
    expect(ma.host, 'missav.ws');
    expect(ma.pathSegments, ['cn', 'search', input]);
    expect(searchUrl(1, '  '), isNull);
  });
}
