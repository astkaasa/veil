import 'list_filters.dart';
import 'prefs.dart';

/// Only retain the destination and selected controls, never a page of results.
class PageVisit {
  PageVisit(this.url) : wasPrivate = privateMode;
  static const historyRoute = 'veil:history';
  bool wasPrivate;
  String url;
  String? origin;
  Set<LocalFilter> local = {};
  Map<String, String> labels = {};
}

class ForwardHistory {
  final _pages = <PageVisit>[];
  bool get available => !privateMode && _pages.isNotEmpty;
  void clear() => _pages.clear();

  void returned(PageVisit page) {
    if (privateMode || page.wasPrivate) return;
    if (_pages.length >= 32) _pages.removeAt(0);
    _pages.add(page);
  }

  PageVisit? take() => available ? _pages.removeLast() : null;
}

final forwardHistory = ForwardHistory();
