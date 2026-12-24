import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil_desktop/web_session.dart';
import 'windows_playback_search_test.dart' show PlayerWindow;

class Delayed extends PlayerWindow {
  @override
  Future<String?> evaluateJavaScript(String script) async {
    Timer(const Duration(milliseconds: 30), close);
    await Future<void>.delayed(const Duration(milliseconds: 550));
    return super.evaluateJavaScript(script);
  }
}

void main() {
  test('handover with result within one second', () async {
    final session = WebSession(
      Directory.systemTemp,
      windows: true,
      create: ({configuration}) async =>
          configuration!.openHidden ? PlayerWindow() : Delayed(),
    );
    await session.open('https://missav.ws/cn/sample-001', player: true);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(session.media?['url'], 'https://surrit.com/demo/master.m3u8');
    session.dispose();
  });
}
