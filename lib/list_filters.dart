import 'package:html/dom.dart';

/// Only parameters for actual list controls are editable. Search terms,
/// navigation, tracking and language links are never selectable facets.
const filterNames = {
  'o': '排序',
  'l': '首字母',
  'sort': '排序',
  'order': '排序',
  'order_by': '排序',
  't': '时间范围',
  'period': '时间范围',
  'p': '制作类型',
  'performerType': '人物类型',
  'gender': '性别',
  'ethnicity': '族裔',
  'hair': '发色',
  'piercings': '穿孔',
  'tattoos': '纹身',
  'breasttype': '胸型',
  'cup': '罩杯',
  'age': '年龄',
  'country': '地区',
  'duration': '时长',
  'quality': '画质',
  'hd': '高清',
  'vr': 'VR',
  'category': '分类',
  'type': '类型',
  'filter': '类型',
  'year': '年份',
  'release': '发行时间',
  'date': '日期',
};

const _translations = {
  'Most Popular': '最受欢迎',
  'Most Viewed': '观看最多',
  'Most Recent': '最新发布',
  'Most Subscribed': '订阅最多',
  'Trending': '热门',
  'Top Trending': '热门',
  'Top Rated': '评分最高',
  'Top rated': '评分最高',
  'Longest': '时长最长',
  'Alphabetical': '按字母',
  'No. Of Videos': '视频数量',
  'Random': '随机',
  'Daily': '今天',
  'Weekly': '本周',
  'Monthly': '本月',
  'Yearly': '今年',
  'All Time': '不限时间',
  'Professional': '专业制作',
  'Homemade': '自制',
  'Amateur Models': '业余模特',
  'Pornstars': '专业演员',
  'Male': '男性',
  'Female': '女性',
  'Trans Woman': '跨性别女性',
  'Trans Man': '跨性别男性',
  'Yes': '有',
  'No': '无',
  'Other': '其他',
  'Various': '多种',
  'Asian': '亚裔',
  'Black': '黑人',
  'Indian': '印度裔',
  'Latin': '拉丁裔',
  'Middle Eastern': '中东裔',
  'Mixed': '混血',
  'White': '白人',
  'Auburn': '红棕色',
  'Bald': '光头',
  'Blonde': '金色',
  'Brunette': '棕色',
  'Grey': '灰色',
  'Red': '红色',
  'Natural': '自然',
  'Fake': '人工',
};

String _name(String key, String label) {
  if (key == 'performerType' && label == 'amateur') return '业余模特';
  if (key == 'performerType' && label == 'pornstar') return '专业演员';
  final text = label.replaceFirst(RegExp(r'\s*\([\d, .]+\)$'), '').trim();
  if (key == 'hair' && text == 'Black') return '黑色';
  return _translations[text] ?? text;
}

Map<String, String> fieldsOf(Uri uri) => {
  for (final e in uri.queryParameters.entries)
    if (filterNames.containsKey(e.key) && e.value.isNotEmpty) e.key: e.value,
};

Map<String, String> listParameters(Uri uri) => {
  if (uri.queryParameters.containsKey('search'))
    'search': uri.queryParameters['search']!,
  ...fieldsOf(uri),
};

/// A redirect to a broader list must not replace a filtered page or append
/// unrelated cards to it. Normalized URLs and extra site parameters are OK.
bool keepsListSelection(String requested, String received) {
  if (requested == received) return true;
  final source = Uri.parse(requested);
  final target = Uri.parse(received);
  return listParameters(
    source,
  ).entries.every((e) => target.queryParameters[e.key] == e.value);
}

String? _optionKey(Uri base, Uri target) {
  final values = fieldsOf(target);
  final diff = values.keys
      .where((k) => values[k] != base.queryParameters[k])
      .toList();
  if (diff.length == 1) return diff.first;
  if (diff.isEmpty && values.length == 1) return values.keys.first;
  return null;
}

String _path(String path) => path.replaceFirst(RegExp(r'/$'), '');
const _controls =
    '.filterListItem,.filterList,.subFilterList,.mainMenuChannels,#mainMenuChannels,.sortMenu,.sortingList,.filter-options,[data-filter]';
final _skip = RegExp(
  r'^(?:view more|see all|more|show all|next|previous|更多|查看全部|查看更多|下一页|上一页)$',
  caseSensitive: false,
);

bool _control(Element e) {
  bool inMenu = false;
  for (Element? n = e; n != null; n = n.parent) {
    if (n.localName == 'body') break;
    if (n.attributes.containsKey('data-lang') ||
        n.attributes.containsKey('hreflang') ||
        n.attributes.containsKey('data-ad-slot') ||
        n.localName == 'header' ||
        n.localName == 'footer' ||
        n.classes.any((c) => _ignoredClass.hasMatch(c)) ||
        _ignoredClass.hasMatch(n.id)) {
      return false;
    }
    if (n.localName == 'nav') inMenu = true;
    if (n.id == 'mainMenuChannels' || n.classes.contains('mainMenuChannels')) {
      return true;
    }
  }
  return !inMenu;
}

final _ignoredClass = RegExp(
  'language|langmenu|locale|headercontainer|headersubmenu|js-submenu|^menuwrapper|dropdownpornstars|suggestions|viewmore|viewprofile|sponsored|^ads\$|pagination',
  caseSensitive: false,
);

/// Keep a single changed dimension per option. A site link can carry the
/// current values of other groups, or omit them entirely.
Map<String, String> readListFilters(Document doc, Uri base) {
  final path = _path(base.path);
  if (path.isEmpty) return {};
  final result = <String, String>{};
  final scoped = doc.querySelectorAll(_controls);
  final controls = <Element>{};
  for (final n in scoped) {
    if (n.localName == 'a' || n.localName == 'li') controls.add(n);
    controls.addAll(n.querySelectorAll('a[href],li[data-filter][data-value]'));
  }
  for (final a
      in controls.isEmpty ? doc.querySelectorAll('a[href]') : controls) {
    final label = a.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (label.isEmpty ||
        label.length > 48 ||
        _skip.hasMatch(label) ||
        !_control(a)) {
      continue;
    }
    Uri u;
    if (a.localName == 'li') {
      final key = a.attributes['data-filter'] ?? '',
          value = a.attributes['data-value'] ?? '';
      if (!filterNames.containsKey(key) || value.isEmpty || value.length > 70) {
        continue;
      }
      u = base.replace(
        queryParameters: {
          ...(Map.of(base.queryParameters)..remove('page')),
          key: value,
        },
      );
    } else {
      final href = a.attributes['href']?.trim() ?? '';
      if (href.isEmpty || href.startsWith('#') || !href.contains('?')) continue;
      try {
        u = base.resolve(href);
      } on FormatException {
        continue;
      }
    }
    if (u.host != base.host ||
        u.scheme != 'https' ||
        u.port != 443 ||
        u.userInfo.isNotEmpty ||
        u.hasFragment ||
        !{path, '$path/videos'}.contains(_path(u.path)) ||
        u.queryParameters.keys.any(
          (k) =>
              !filterNames.containsKey(k) &&
              (k == 'page' ||
                  k != 'search' ||
                  u.queryParameters[k] != base.queryParameters[k]),
        )) {
      continue;
    }
    final key = _optionKey(base, u);
    if (key == null || u.queryParameters[key]!.length > 70) continue;
    if (key == 'performerType' &&
        u.queryParameters[key] == base.queryParameters[key]) {
      continue;
    }
    result.putIfAbsent(u.toString(), () => label);
  }
  return result;
}

enum LocalFilter {
  preview('有预览'),
  long('10 分钟以上'),
  unseen('未观看'),
  seen('已观看');

  const LocalFilter(this.label);
  final String label;
  bool get usesHistory => this == unseen || this == seen;
}

void toggleLocal(Set<LocalFilter> options, LocalFilter rule) {
  if (options.remove(rule)) return;
  if (rule.usesHistory) options.removeWhere((f) => f.usesHistory);
  options.add(rule);
}

typedef Selection = ({Map<String, String> web, Set<LocalFilter> local});

/// The reset address belongs to this particular list, not to the latest
/// result URL. For instance the model tab defaults to performerType=amateur.
class ListFilters {
  ListFilters(String address, {bool tab = false}) {
    final uri = Uri.parse(address);
    final query = Map.of(uri.queryParameters)..remove('page');
    if (!tab) query.removeWhere((k, _) => filterNames.containsKey(k));
    origin = query.isEmpty
        ? Uri.parse(address.split(RegExp('[?#]')).first)
        : uri.replace(queryParameters: query).removeFragment();
    defaults = fieldsOf(origin);
  }
  late final Uri origin;
  late final Map<String, String> defaults;
  final groups = <String, Map<String, String>>{};
  final _paths = <String, String>{};

  void update(
    String url,
    Map<String, String> links, {
    Map<String, String> labels = const {},
  }) {
    final current = Uri.parse(url);
    for (final entry in links.entries) {
      final target = Uri.tryParse(entry.key);
      if (target == null || target.host != current.host) continue;
      final key = _optionKey(current, target);
      if (key == null) continue;
      final value = target.queryParameters[key]!;
      (groups[key] ??= {})[value] = _name(key, entry.value);
      _paths[key] = target.path;
    }
    for (final e in fieldsOf(current).entries) {
      (groups[e.key] ??= {}).putIfAbsent(
        e.value,
        () => labels[e.key] ?? _name(e.key, e.value),
      );
    }
  }

  void choose(Map<String, String> web, String key, String? value) {
    if (value == null) {
      web.remove(key);
    } else {
      web[key] = value;
    }
    if (key == 'o' && value != 'al' && value != 'a') web.remove('l');
  }

  Iterable<String> get keys => filterNames.keys.where(groups.containsKey);
  List<String> changed(Map<String, String> web) => [
    for (final k in keys)
      if (web[k] != defaults[k]) k,
  ];
  String label(String key, String? value) =>
      groups[key]?[value] ?? value ?? '默认';

  String address(Map<String, String> web) {
    final keys = changed(web);
    if (keys.isEmpty) return origin.toString();
    final query = Map.of(origin.queryParameters)
      ..removeWhere((k, _) => filterNames.containsKey(k));
    query.addAll(web);
    final path = keys.map((k) => _paths[k]).whereType<String>().firstOrNull;
    return origin.replace(path: path, queryParameters: query).toString();
  }
}
