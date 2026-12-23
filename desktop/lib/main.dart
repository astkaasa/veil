import 'package:veil/main.dart' show startVeil;

import 'desktop.dart';

Future<void> main(List<String> args) => startVeil(DesktopPlatform(args));
