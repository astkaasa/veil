import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'platform.dart';

int gridColumns(double width, int phoneColumns) {
  if (!host.desktop || width < 500) return phoneColumns;
  return (width / 215).round().clamp(3, 8);
}

class AdaptiveShell extends StatelessWidget {
  const AdaptiveShell({
    required this.destinations,
    required this.index,
    required this.select,
    required this.body,
    super.key,
  });
  final List<NavigationDestination> destinations;
  final int index;
  final ValueChanged<int> select;
  final Widget body;
  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final side = host.desktop && width >= 600;
    final extended = width >= 980;
    final colors = Theme.of(context).colorScheme;
    final line = BorderSide(
      width: .5,
      color: colors.outlineVariant.withValues(alpha: .65),
    );
    final bar = DecoratedBox(
      decoration: BoxDecoration(border: Border(top: line)),
      position: DecorationPosition.foreground,
      child: NavigationBar(
        height: 62,
        animationDuration: const Duration(milliseconds: 210),
        selectedIndex: index,
        onDestinationSelected: select,
        destinations: destinations,
      ),
    );
    return Scaffold(
      bottomNavigationBar: side ? null : bar,
      // Keep the content at the same element position when resizing.
      body: !host.desktop
          ? body
          : Row(
              children: [
                SizedBox(
                  width: side ? (extended ? 160 : 76) : 0,
                  child: side ? _sidebar(colors, line, extended) : null,
                ),
                Expanded(child: body),
              ],
            ),
    );
  }

  Widget _sidebar(ColorScheme colors, BorderSide line, bool extended) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        border: Border(right: line),
      ),
      child: ListView(
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 20, top: 4),
            child: Text(
              'Veil',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w800,
                color: colors.primary,
              ),
            ),
          ),
          for (final (i, d) in destinations.indexed) ...[
            if (i == 4) const Divider(height: 28, indent: 10, endIndent: 10),
            _destination(i, d, colors, extended),
          ],
        ],
      ),
    );
  }

  Widget _destination(
    int i,
    NavigationDestination d,
    ColorScheme colors,
    bool extended,
  ) {
    final active = index == i;
    final color = active ? colors.onPrimaryContainer : colors.onSurfaceVariant;
    final label = Text(
      d.label,
      style: TextStyle(
        fontSize: extended ? 15 : 12,
        fontWeight: active ? FontWeight.bold : FontWeight.normal,
        color: color,
      ),
    );
    final icon = IconTheme(
      data: IconThemeData(size: 21, color: color),
      child: active ? d.selectedIcon ?? d.icon : d.icon,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: active ? colors.primaryContainer : Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: Semantics(
          selected: active,
          button: true,
          child: InkWell(
            onTap: () => select(i),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 11),
              child: Flex(
                mainAxisAlignment: MainAxisAlignment.center,
                direction: extended ? Axis.horizontal : Axis.vertical,
                spacing: extended ? 16 : 5,
                children: [icon, label],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

void pageBack(BuildContext context) {
  if (ModalRoute.of(context)?.isCurrent == true) {
    Navigator.maybePop(context);
  }
}

class DesktopButtons extends StatelessWidget {
  const DesktopButtons({
    required this.child,
    required this.onForward,
    super.key,
  });
  final Widget child;
  final VoidCallback onForward;
  @override
  Widget build(BuildContext context) {
    if (!host.desktop) return child;
    return Listener(
      onPointerDown: (event) {
        if (event.buttons == kBackMouseButton) {
          pageBack(context);
        }
        if (event.buttons == kForwardMouseButton &&
            ModalRoute.of(context)?.isCurrent == true) {
          onForward();
        }
      },
      child: child,
    );
  }
}

Future<void> cardMenu(
  BuildContext context,
  Offset point, {
  required String url,
  required VoidCallback open,
  VoidCallback? toggle,
  required bool marked,
}) async {
  final box = Overlay.of(context).context.findRenderObject() as RenderBox;
  final action = await showMenu<String>(
    context: context,
    position: RelativeRect.fromRect(
      Rect.fromLTWH(point.dx, point.dy, 0, 0),
      Offset.zero & box.size,
    ),
    items: [
      const PopupMenuItem(value: 'open', child: Text('打开详情')),
      if (toggle != null)
        PopupMenuItem(value: 'save', child: Text(marked ? '取消收藏' : '收藏')),
      const PopupMenuItem(value: 'copy', child: Text('复制链接')),
      const PopupMenuItem(value: 'web', child: Text('在浏览器打开')),
    ],
  );
  if (!context.mounted) return;
  switch (action) {
    case 'open':
      open();
    case 'save':
      toggle?.call();
    case 'web':
      await host.browser(url);
    case 'copy':
      await Clipboard.setData(ClipboardData(text: url));
  }
}
