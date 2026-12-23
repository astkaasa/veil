import 'package:veil/main.dart' show startVeil;

import 'desktop.dart';

Future<void> main(List<String> args) {
  final platform = DesktopPlatform(args);
  return startVeil(platform, loader: (url) => platform.web.load(url));
}
