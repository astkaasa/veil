import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import 'highlights.dart';
import 'list_filters.dart';
import 'platform.dart';

export 'platform.dart';

const homes = ['https://www.pornhub.com/', 'https://missav.ws/cn'];
const domains = ['pornhub.com', 'missav.ws', 'missav.com', 'missav.ai'];

int siteOf(Uri u) {
  if (u.scheme != 'https' || u.userInfo.isNotEmpty || u.port != 443) return -1;
  final i = domains.indexWhere((d) => u.host == d || u.host.endsWith('.$d'));
  return i > 0 ? 1 : i;
}

List<String> missavParts(Uri uri) {
  final parts = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  if (parts.isNotEmpty && RegExp(r'^dm[0-9]+$').hasMatch(parts.first)) {
    parts.removeAt(0);
  }
  if (parts.isNotEmpty &&
      RegExp(
        r'^(cn|en|ja|jp|ko|zh|tw|vi|th|id|ms|de|fr|es|pt|ru|it)(-[a-zA-Z]+)?$',
      ).hasMatch(parts.first)) {
    parts.removeAt(0);
  }
  return parts;
}

String? phVideoId(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || siteOf(uri) != 0 || uri.path != '/view_video.php') {
    return null;
  }
  final key = uri.queryParameters['viewkey'];
  return key == null || key.isEmpty ? null : key;
}

String itemIdentity(String url) {
  final key = phVideoId(url);
  return key == null ? url : 'ph/$key';
}

bool sameFeed(String current, String next) {
  final base = Uri.parse(current);
  if (siteOf(base) != 0 ||
      !{'', '/', '/recommended', '/recommended/'}.contains(base.path)) {
    return true;
  }
  final target = Uri.parse(next);
  return siteOf(target) == 0 &&
      base.path.replaceFirst(RegExp(r'/$'), '') ==
          target.path.replaceFirst(RegExp(r'/$'), '');
}

String nextListPage(Uri current, String next) {
  if (next.isEmpty) return '';
  final target = Uri.parse(next);
  if (current.host != target.host || !sameFeed(current.toString(), next)) {
    return '';
  }
  final path = current.path.replaceFirst(RegExp(r'/$'), '');
  final dest = target.path.replaceFirst(RegExp(r'/$'), '');
  if (dest != path && dest != '$path/videos') return '';
  final carry = listParameters(current);
  if (carry.isEmpty) return next;
  final result = target.replace(
    queryParameters: {...target.queryParameters, ...carry},
  );
  return result == current ? '' : result.toString();
}

class TileData {
  const TileData(
    this.url,
    this.title, {
    this.cover = '',
    this.clip = '',
    this.listUrl = '',
    this.time = '',
    this.author = '',
    this.profile = '',
  });
  final String url, title, cover, clip, listUrl, time, author, profile;
  bool get canPreview => clip.isNotEmpty || phVideoId(url) != null;
}

class Catalog {
  Catalog(this.url, this.title);
  final String url, title;
  final entries = <TileData>[];
  final filters = <String, String>{},
      sources = <String, String>{},
      profiles = <String, String>{};
  String next = '', poster = '', moreVideos = '';
  DateTime fetched = DateTime.now();
  Highlights highlights = const Highlights();
  String? agent, sourceIssue;
  int? probeMs;
  bool sourceCached = false;
  bool persist = true;
  bool video = false, verify = false;
}

String clean(String? s) => (s ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
String attr(Element? e, List<String> keys) {
  for (final k in keys) {
    final v = e?.attributes[k];
    if (v != null && v.trim().isNotEmpty && !v.startsWith('data:')) {
      return v.trim();
    }
  }
  return '';
}

// PH sometimes puts the media book on the link, a lazy image or the card
// itself. A placeholder (e.g. data-preview="true") must not hide a real URL.
String _phClip(
  Element card,
  Element? img,
  Element? anchor,
  String Function(String?) asset,
) {
  const fields = [
    'data-mediabook',
    'data-media-book',
    'data-mediabook-url',
    'data-preview-url',
    'data-preview-src',
    'data-video-preview',
    'data-preview',
    'data-webm',
    'data-mp4',
  ];
  String fallback = '';
  String find(Element? e) {
    if (e == null) return '';
    final media = e.localName == 'video' || e.localName == 'source';
    for (final key in media ? const ['data-src', 'src', ...fields] : fields) {
      final value = e.attributes[key];
      if (value == null || value.isEmpty) continue;
      final url = asset(value.replaceAll(r'\/', '/'));
      if (url.isEmpty) continue;
      final uri = Uri.parse(url);
      final path = uri.path.toLowerCase();
      if (path.endsWith('.webm') ||
          path.endsWith('.mp4') ||
          path.endsWith('.m3u8')) {
        return url;
      }
      // A CDN may serve a video from a signed path without a file extension.
      if (fallback.isEmpty &&
          uri.host.endsWith('.phncdn.com') &&
          path.isNotEmpty &&
          !path.endsWith('/') &&
          !path.split('/').last.contains('.')) {
        fallback = url;
      }
    }
    return '';
  }

  for (final e in [img, anchor, card]) {
    final url = find(e);
    if (url.isNotEmpty) return url;
  }
  for (final e in card.querySelectorAll(
    'img,video,video source,[data-mediabook],[data-preview-url],[data-preview],[data-video-preview]',
  )) {
    if (e == img ||
        e == anchor ||
        e.closest('.ads,.sponsored,.gifVideo') != null) {
      continue;
    }
    final url = find(e);
    if (url.isNotEmpty) return url;
  }
  return fallback;
}

Catalog decodePage((String, String) input) {
  final (address, body) = input;
  final base = Uri.parse(address);
  final site = siteOf(base);
  if (site < 0) throw const FormatException();
  final d = html.parse(body);
  String resolve(String? raw, {bool asset = false}) {
    if (raw == null || raw.trim().isEmpty || raw.startsWith('#')) return '';
    try {
      final u = base.resolve(raw.trim());
      if (u.scheme != 'https' ||
          u.userInfo.isNotEmpty ||
          u.host.isEmpty ||
          u.port != 443) {
        return '';
      }
      if (asset || siteOf(u) == site) return u.toString();
    } on FormatException {
      return '';
    }
    return '';
  }

  String asset(String? raw) => resolve(raw, asset: true);
  String link(Element? e) => resolve(e?.attributes['href']);
  final title = clean(
    d.querySelector('h1')?.text ?? d.querySelector('title')?.text,
  );
  final page = Catalog(address, title);
  if (d.querySelector(
            '#challenge-form,#cf-challenge-running,#challenge-stage,form[action*="/cdn-cgi/challenge-platform/"],.g-recaptcha[data-sitekey] form',
          ) !=
          null ||
      RegExp(
        r'^(just a moment|attention required!.*cloudflare|verify you are human)',
        caseSensitive: false,
      ).hasMatch(title) ||
      d.querySelector('#age-verification-container') != null &&
          d.querySelector('.videoBox') == null) {
    page.verify = true;
    return page;
  }
  final path = base.path;
  final channels = path == '/channels' || path == '/channels/';
  final models = [
    '/pornstars',
    '/models',
    '/pornstars/',
    '/models/',
  ].contains(path);
  final primary = site == 1
      ? d.querySelector('video.player,video#video')
      : null;
  page.video =
      path == '/view_video.php' ||
      site == 1 &&
          (primary != null ||
              d.querySelector(
                    'meta[property="og:type"][content*="video"],#player,video#video,video.plyr__video-embed,#player-container,video[controls],video[data-poster]',
                  ) !=
                  null ||
              RegExp(
                r'/[a-z0-9]+-\d+[a-z]*$',
                caseSensitive: false,
              ).hasMatch(path));
  page.poster = asset(
    d.querySelector('meta[property="og:image"]')?.attributes['content'],
  );
  String cover(Element? img) => asset(
    attr(img, [
      'data-image',
      'data-thumb_url',
      'data-src',
      'data-original',
      'src',
    ]),
  );
  final seen = {itemIdentity(address)};
  final actresses = site == 1 && RegExp(r'/actresses/?$').hasMatch(path);
  final selector = actresses
      ? 'a[href*="/actresses/"]'
      : channels
      ? '.mainChannels,.channelGridWrapper .channelsWrapper'
      : models
      ? '.modelLi,.pornstarLi'
      : site == 0
      ? '.videoBox,.videoblock,li[data-video-vkey]'
      : '.thumbnail,.video-item,.video-card';
  for (final card in d.querySelectorAll(selector)) {
    if (card.closest(
          'header,nav,.headerContainer,.headerContainerColumn,.dropdownPornstarsList,.dropdownMenu,.ads,[data-ad-slot],.sponsored',
        ) !=
        null) {
      continue;
    }
    final anchor = actresses
        ? card
        : card.querySelector(
            channels
                ? 'a[href*="/channels/"]'
                : models
                ? 'a[href*="/model/"],a[href*="/pornstar/"]'
                : site == 0
                ? 'a[href*="view_video.php"]'
                : 'a[href]',
          );
    final url = link(anchor);
    if (url.isEmpty ||
        (actresses &&
            !RegExp(r'/actresses/[^/]+/?$').hasMatch(Uri.parse(url).path)) ||
        (site == 1 && Uri.parse(url).path.endsWith('/undefined')) ||
        !seen.add(itemIdentity(url))) {
      continue;
    }
    final img = anchor?.querySelector('img') ?? card.querySelector('img');
    final name = clean(
      card
          .querySelector(
            '.usernameLink,.performerCardName,.title a,a.text-secondary',
          )
          ?.text,
    );
    final label = attr(anchor, ['title']);
    final fallback = attr(img, ['alt', 'title']);
    final text = name.isNotEmpty
        ? name
        : label.isNotEmpty
        ? label
        : fallback.isNotEmpty
        ? fallback
        : clean(
            card.parent
                    ?.querySelector('a.text-secondary,a.text-nord6,.text-sm a')
                    ?.text ??
                anchor?.text,
          );
    final author = card.querySelector(
      'a[href*="/channels/"],a[href*="/model/"],a[href*="/pornstar/"],a[href*="/actresses/"]',
    );
    String clip = '';
    if (site == 0 && !channels && !models) {
      clip = _phClip(card, img, anchor, asset);
    } else if (site == 1) {
      final video = card.querySelector('video');
      var raw = attr(img, [
        'data-mediabook',
        'data-preview',
        'data-preview-url',
      ]);
      if (raw.isEmpty) raw = attr(video, ['data-src', 'src', 'data-mp4']);
      if (raw.isEmpty) {
        raw = attr(video?.querySelector('source'), ['data-src', 'src']);
      }
      clip = asset(raw);
    }
    page.entries.add(
      TileData(
        url,
        text.isEmpty ? Uri.parse(url).pathSegments.last : text,
        cover: cover(img),
        clip: clip,
        listUrl: address,
        time: clean(
          card
              .querySelector(
                '.duration,.time,.absolute.bottom-1,.absolute.bottom-2',
              )
              ?.text,
        ),
        author: channels || models ? '' : clean(author?.text),
        profile: link(author),
      ),
    );
  }
  page.next = link(
    d.querySelector(
      'link[rel="next"],a[rel="next"],.page_next a,a[aria-label="Next"]',
    ),
  );
  if (page.next == address) page.next = '';
  if (!page.video) {
    page.filters.addAll(readListFilters(d, base));
    if (site == 0 &&
        base.path == '/' &&
        Uri.tryParse(page.next)?.path == '/video') {
      page.moreVideos = base.resolve('/video').toString();
    }
    page.next = nextListPage(base, page.next);
  } else {
    for (final a in d.querySelectorAll('a[href]')) {
      final raw = a.attributes['href']!;
      if (!raw.contains('/actresses/') &&
          !raw.contains('/channels/') &&
          !raw.contains('/model/') &&
          !raw.contains('/pornstar/')) {
        continue;
      }
      final url = link(a);
      if (url.isEmpty || url == address) continue;
      final u = Uri.parse(url);
      final label = clean(a.text);
      if (label.isEmpty || label.length > 48) continue;
      if (RegExp(
            r'^/(channels|model|pornstar|(?:dm[0-9]+/)?(?:[\w-]+/)?actresses)/',
          ).hasMatch(u.path) &&
          a.closest(
                'header,nav,.headerContainer,.headerContainerColumn,.dropdownPornstarsList,.videoBox,.videoblock,.thumbnail,.performerCard',
              ) ==
              null &&
          page.profiles.length < 12) {
        page.profiles[url] = label;
      }
    }
    page.highlights = Highlights.parse(d, body);
    for (final e in d.querySelectorAll(
      'video[src],video[data-src],video source,meta[property="og:video:url"],meta[property="og:video"],meta[property="og:video:secure_url"],meta[itemprop="contentUrl"],link[as="video"]',
    )) {
      if (primary != null && e != primary && e.parent != primary) continue;
      if (e.classes.contains('preview') ||
          e.parent?.classes.contains('preview') == true) {
        continue;
      }
      if (e.closest(
            '.thumbnail,.videoBox,.gifVideo,.ads,.videoblock,.sponsored,[data-ad-slot]',
          ) !=
          null) {
        continue;
      }
      final url = asset(attr(e, ['src', 'data-src', 'content', 'href']));
      if (url.isNotEmpty &&
          (RegExp(
                r'\.(mp4|webm|m3u8)([?#]|$)',
                caseSensitive: false,
              ).hasMatch(url) ||
              [
                'application/vnd.apple.mpegurl',
                'application/x-mpegurl',
                'video/mp4',
              ].contains(e.attributes['type']?.toLowerCase()))) {
        page.sources['默认'] = url;
      }
    }
    // A site-managed player may use a session-local blob. Never play an
    // unrelated trailer from page metadata in place of the main video.
    if (primary != null &&
        (primary.attributes['src'] ?? '').startsWith('blob:')) {
      return page;
    }
    for (final e in d.querySelectorAll('script[type="application/ld+json"]')) {
      try {
        final data = jsonDecode(e.text);
        if (data is Map && data['contentUrl'] is String) {
          final url = asset(data['contentUrl']);
          if (url.isNotEmpty) page.sources['默认'] = url;
        }
      } on FormatException {
        continue;
      }
    }
    if (site == 1 && page.sources.isEmpty) {
      // Plain media declarations only. Dynamic players open in the site's own session.
      final publicUrl = RegExp(
        r"""(?:const|let|var)\s+(?:source|hlsUrl|videoUrl)\s*=\s*["'](https://[^"'\s]+\.(?:m3u8|mp4)(?:\?[^"'\s]*)?)["']""",
        caseSensitive: false,
      );
      for (final script in d.querySelectorAll('script:not([src])')) {
        final raw = publicUrl.firstMatch(script.text)?.group(1);
        if (raw != null && asset(raw).isNotEmpty) {
          page.sources['默认'] = asset(raw);
          break;
        }
      }
    }
    // Read declarative quality options only. Do not execute page scripts.
    final match = RegExp(
      r'"mediaDefinitions"\s*:\s*(\[\s*\{.*?\}\s*\])',
      dotAll: true,
    ).firstMatch(body);
    if (match != null) {
      try {
        for (final item in jsonDecode(match[1]!) as List) {
          if (item is! Map || item['videoUrl'] is! String) continue;
          final url = asset(item['videoUrl']);
          if (RegExp(r'\.(mp4|m3u8)(\?|$)').hasMatch(url)) {
            final q = int.tryParse('${item['quality']}');
            page.sources[q == null ? '自动' : '${q}p'] = url;
          }
        }
      } on FormatException {
        /* The page may only offer a web player. */
      }
    }
  }
  return page;
}

Catalog _decodeBytes((String, Uint8List) input) =>
    decodePage((input.$1, utf8.decode(input.$2, allowMalformed: true)));

final _client = HttpClient()
  ..connectionTimeout = const Duration(seconds: 12)
  ..maxConnectionsPerHost = 4
  ..idleTimeout = const Duration(seconds: 25);
Future<Catalog> fetchPage(String url) async {
  final client = _client;
  var uri = Uri.parse(url);
  for (var n = 0; n < 6; n++) {
    if (siteOf(uri) < 0) throw const FormatException();
    final cookie = await host.cookies(uri.toString());
    final request = await client.getUrl(uri);
    request.followRedirects = false;
    final agent = host.userAgent(uri.toString());
    if (agent != null) request.headers.set('User-Agent', agent);
    if (cookie != null && cookie.isNotEmpty) {
      request.headers.set('Cookie', cookie);
    }
    request.headers.set('Accept-Language', 'zh-CN,zh;q=0.9,en;q=0.7');
    final response = await request.close().timeout(const Duration(seconds: 18));
    if (response.statusCode != 200) await response.listen(null).cancel();
    if (response.isRedirect) {
      uri = uri.resolve(response.headers.value('location')!);
      continue;
    }
    if ([401, 403, 429, 503].contains(response.statusCode)) {
      return Catalog(url, '')..verify = true;
    }
    if (response.statusCode != 200) {
      throw HttpException('HTTP ${response.statusCode}');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(const Duration(seconds: 15))) {
      bytes.add(chunk);
      if (bytes.length > 10 * 1024 * 1024) throw const FormatException();
    }
    final parsed = await compute(_decodeBytes, (
      uri.toString(),
      bytes.takeBytes(),
    ));
    parsed.agent = agent;
    parsed.persist = !RegExp(
      'private|no-store|no-cache|max-age=0',
      caseSensitive: false,
    ).hasMatch(response.headers['cache-control']?.join(',') ?? '');
    return parsed;
  }
  throw const HttpException('重定向次数过多');
}

extension _Ancestors on Element {
  Element? closest(String list) {
    final keys = list.split(',');
    for (Element? p = this; p != null; p = p.parent) {
      if (keys.contains(p.localName) ||
          p.classes.any((c) => keys.contains('.$c')) ||
          p.attributes.containsKey('data-ad-slot')) {
        return p;
      }
    }
    return null;
  }
}

Map<String, String> mediaHeaders(String page, String media) {
  final from = Uri.tryParse(page);
  final to = Uri.tryParse(media);
  if (from == null || to == null || siteOf(from) < 0 || to.scheme != 'https') {
    return {};
  }
  // Match browser cross-origin referrer policy. Never send a search or session token to a CDN.
  return {
    if (_client.userAgent != null) 'User-Agent': _client.userAgent!,
    'Referer': from.origin == to.origin
        ? from.removeFragment().toString()
        : '${from.origin}/',
  };
}

String tabUrl(int i, int tab) {
  final links = i == 0
      ? [
          homes[0],
          '${homes[0]}recommended',
          '${homes[0]}channels',
          '${homes[0]}pornstars?performerType=amateur',
        ]
      : [
          homes[1],
          '${homes[1]}/today-hot',
          '${homes[1]}/new',
          '${homes[1]}/actresses',
        ];

  return links[tab];
}
