// Local test pattern only. Run with a separate XDG_DATA_HOME on Linux.
import 'dart:async';
import 'dart:io';
import 'package:flutter/widgets.dart';
import 'package:veil/catalog.dart';
import 'package:veil/main.dart' show Veil;
import 'package:veil/player.dart';
import 'package:veil_desktop/desktop.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  host = DesktopPlatform([]);
  await host.initialize();
  final sample = File(Platform.environment['VEIL_SAMPLE']!).absolute;
  if (!sample.existsSync()) throw ArgumentError('Provide a local VEIL_SAMPLE');
  final video = sample.uri.toString();
  Future<Catalog> load(String url) async {
    final result = Catalog(url, 'Veil  •  Test pattern')..persist = false;
    if (url.contains('view_video.php')) {
      result.video = true;
      result.sources['720p'] = video;
    }
    for (var i = 1; i <= 24; i++) {
      result.entries.add(
        TileData(
          '${homes.first}view_video.php?viewkey=sample$i',
          'Video $i',
          time: '1:00',
          clip: video,
        ),
      );
    }
    return result;
  }

  stdout.writeln(
    'foreground=${host.foreground} state=${WidgetsBinding.instance.lifecycleState}',
  );
  runApp(Veil(homes.first, loader: load));
  void inspect(Element e) {
    if (e.widget is ClipPreview) stdout.writeln('preview attached');
    if (e is StatefulElement && e.state is MovieState) {
      final value = (e.state as MovieState).video?.value;
      if (value != null) {
        stdout.writeln(
          'playing=${value.isPlaying} position=${value.position.inMilliseconds} size=${value.size.width}x${value.size.height} error=${value.hasError}',
        );
      }
    }
    e.visitChildren(inspect);
  }

  Timer.periodic(const Duration(seconds: 1), (_) {
    WidgetsBinding.instance.rootElement?.visitChildren(inspect);
  });
}
