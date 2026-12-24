# Veil 桌面端代码审查

审查对象：`github.com/astkaasa/veil` 默认分支 `main`。  
对照基线：此前构建提交 `95b5199bf8394c6e31ba60cc06317b44ab0251b3`，版本 `3.1.2+16`，说明为 “Release Veil 3.1.2 desktop sources for Windows, Linux and macOS”。  
本次只读代码，未改源码，未开 PR，未编译或启动应用。

## 1. 当前提交与版本

已检出最新 `origin/main`。

| 项 | 值 |
| --- | --- |
| 提交 | `d678405612ac5160e716ec94da3ff3abb45c1bc6` |
| 时间 | 2026-12-24 09:55（Asia/Shanghai） |
| 说明 | Veil 3.1.3 desktop: stabilize search tabs and retry dynamic playback on Windows, Linux and macOS `[skip ci]` |
| 桌面版本 | `desktop/pubspec.yaml` 为 **3.1.3+17** |
| 相对 3.1.2 | `main` 只前进了这 1 个提交 |

根目录 `pubspec.yaml` 仍写 `3.1.0+14`。README 已改为以 `desktop/pubspec.yaml` 为准。

3.1.3 改动文件：

- `/agent/repos/veil/desktop/lib/web_session.dart`
- `/agent/repos/veil/lib/reader.dart`
- `/agent/repos/veil/desktop/test/windows_playback_search_test.dart`（新增）
- `/agent/repos/veil/desktop/pubspec.yaml`
- `/agent/repos/veil/README.md`、`/agent/repos/veil/build.cmd`、`/agent/repos/veil/build.command`、`/agent/repos/veil/.github/workflows/windows.yml`（版本号与产物名）

提交带 `[skip ci]`，仓库里的 Windows workflow 不会因这次推送自动跑。

## 2. 最新修复声称什么，代码是否支持

提交说明声称两件事：稳定搜索标签，以及在 Windows、Linux、macOS 上重试动态播放。

### 2.1 稳定搜索标签

3.1.2 用 `Navigator.canPop(context)` 判断是否显示返回态标题。首页标签上的 `Reader` 挂在 `MaterialApp` 的首个路由里。打开搜索、更多、筛选这类底部面板后，导航栈可以 pop，`canPop` 变为 true，标题栏会从 `Pornhub` / `MissAV` 切换成返回样式，站点切换入口消失。

3.1.3 改为：

```721:722:/agent/repos/veil/lib/reader.dart
    // Modal sheets change the navigator stack, not the identity of this page.
    final back = ModalRoute.of(context)?.isFirst == false;
```

首页标签所在路由 `isFirst == true`，面板开关不再改标题。推入的详情页、搜索结果页 `isFirst == false`，仍显示返回标题。  
`/agent/repos/veil/desktop/test/windows_playback_search_test.dart` 覆盖了打开搜索后 `Pornhub` 位置不变、标题栏仍能点到 `MissAV`。

**结论：这项修复与代码一致，针对的是真实的标题栏错位。** 面板本身仍由原来的 `showModalBottomSheet` 打开，搜索提交路径没有改。

### 2.2 重试动态播放

MissAV 详情页经常只有 `blob:` 播放器。`/agent/repos/veil/lib/catalog.dart` 在主视频 `src` 为 blob 时直接返回空 `sources`，避免把预告片当成正片。桌面端要靠页面里已经出现的 m3u8 才能原生播放。

3.1.3 做了这些改动：

1. **站点播放器取样放宽。** 3.1.2 要求 `video.currentTime > 0`，用户必须先在站点窗口里播起来。3.1.3 的 `_snapshot` 在存在 `currentSrc`/`src` 或已播放时，就从当前地址和 `performance` 资源列表里找 m3u8。轮询从 900ms 改为 250ms，并在导航结束时立刻再取一次。
2. **隐藏读页时等待迟到的主列表。** 浏览器会话读到 MissAV 视频页且 `sources` 仍空时，最多再等 2.5 秒，调用 `_stream` 填 `sources['自动']`。注释写明不代为点击播放或验证。
3. **Windows 在尚无会话标记时，对 MissAV 空源详情再走一遍 WebView2。** `load()` 先 `fetchPage`；若是 Windows、MissAV、视频页、未要求验证、且没有源，再用同一 WebView2 配置隐藏打开该页。
4. **界面增加「重试原生播放」和「在浏览器打开」。** 前者调用 `load(url, refresh: true)`，重新走加载，而不是 Android 那条 `resolveNative`。桌面端 `resolveNative` 开头就因 `host.desktop` 返回。
5. **`_stream` 校验收紧。** 页面必须仍是同一 MissAV 条目（`missavParts`），流必须是 https、443、`.m3u8`，主机为 MissAV 或 `surrit.com`，路径不含 preview/trailer/`/ads/`。3.1.2 站点播放器只比较 origin+path，并且几乎原样收下脚本返回的字符串。

**代码能支持的部分：**

- 若播放列表在未点击播放前就已经请求，隐藏读页和站点窗口都更容易拿到主 m3u8。
- Windows 上，HTTP 已拿到详情 HTML、只是源为空时，不必先手动开验证窗，也可以用已有 WebView2 配置再读一次。
- 用户点「重试原生播放」会重新加载详情；若此时已有浏览器会话，会再次走 2.5 秒取样。
- 单元测试用假 WebView 验证了：blob 详情可补上 `surrit.com/.../master.m3u8`；错误条目、preview 列表、伪造 `surrit.com.example.org` 会被拒绝。

**代码不能充分支持的部分：**

- 隐藏页和 macOS/Linux 读页都禁止自动播放（macOS 目录页 `mediaTypesRequiringUserActionForPlayback = .all`，Linux 静音且不展示）。若站点要等用户点击才请求 m3u8，2.5 秒等待仍然拿不到源。提交说明里的“不代为播放”与这一点一致，但也意味着动态播放仍可能失败。
- macOS / Linux 在 `handles(url) == false` 时，`load()` 只走 `fetchPage`，没有 Windows 那条空源回退。此时「重试原生播放」只是再做一次无 Cookie 的 HTTP 抓取，blob 详情仍会空源。要等用户开过验证窗或站点播放器、`open()` 把站点写入 `_sites` 之后，重试才会走 WKWebView / WebKitGTK。
- 测试没有真实 MissAV、WebView2、WKWebView，不能证明线上播放器会在未播放时暴露 m3u8。

**结论：搜索标签修复成立。动态播放重试在“列表已经出现在页面里”时说得通；对“必须先播放才出列表”的页面，以及尚未建立浏览器会话的 macOS/Linux，提交说明覆盖得过满。**

### 2.3 与 3.1.2 已有能力的关系

WebView2 配置复用不是 3.1.3 新做的。3.1.1/3.1.2 已把所有 Windows 窗口指到 `{应用支持目录}\WebView2`，并用隐藏锚点窗口避免最后一个 WebView2 关闭后丢掉会话 Cookie。3.1.3 的空源回退继续走同一个 `_window()`，因此会复用该配置。  
macOS 验证窗用插件默认 `WKWebView()`，目录读取用 `WKWebsiteDataStore.default()`，两者默认就是同一持久存储。Linux 验证窗与 `site_session.h` 都用默认 WebKit 上下文，Cookie 文件在 `app.lume.veil/webkit/cookies.sqlite`。

## 3. 这些改动带来的新风险

1. **取样条件放宽后，可能拿到同页其它 m3u8。**  
   `_snapshot` 不再要求已经播放，并从全部 resource 记录里收集 `.m3u8`。相关推荐若也请求了 `master.m3u8`，且路径不含 preview/trailer/`/ads/`，排序只能优先 `master|playlist`，不能保证是当前正片。3.1.2 至少要求主视频 `currentTime > 0`，误取窗口更小。

2. **关窗后只再等 350ms，而 `_stream` 超时是 1 秒。**  
   用户在一次脚本取样尚未返回时关闭站点播放器，若这次执行超过 350ms，`open()` 先返回，随后 `finally` 把 `_visible` 置空，迟到的结果因 `_visible == view` 不成立被丢弃。界面会停在无源状态。

3. **隐藏读页的 2.5 秒等待遇到一次异常就整段放弃。**  
   `_read` 里 `_stream` 抛错（含 1 秒超时、JSON 损坏）会 `break`，后面的 250ms 重试不再进行。

4. **Windows 无会话时，MissAV 详情可能先 HTTP 再隐藏 WebView2，失败被吞掉。**  
   WebView 超时或解析失败时，`load()` 退回 HTTP 结果。用户只看到空源和重试，看不到浏览器读取失败。若 HTTP 已被 403 标成需要验证，则根本不会走这条回退。

5. **「重试原生播放」在 macOS/Linux 首次打开时容易空转。**  
   按钮始终出现在桌面 MissAV 空源页。没有 `_sites` 时，刷新仍是 `fetchPage`。用户会以为重试无效。

6. **测试会给人“三端都已修好”的印象。**  
   假窗口的 `evaluateJavaScript` 直接返回固定 m3u8，不经过真实播放器、导航拦截或 Cookie。交接测试在 320ms 关窗也能拿到流，只说明假实现足够快。

## 4. 发现的问题

每条都给出文件和原因。含 3.1.3 新问题，以及 3.1.2 已有、这次仍在的问题。

### 4.1 3.1.3 相关

1. **`/agent/repos/veil/desktop/lib/web_session.dart`（`_snapshot`，约 316–324 行）**  
   主视频选择器放宽到 `#player video`，取样不再要求播放。资源列表是整页的 m3u8。当前条目校验只保证页面 URL 没换，不保证列表属于主播放器。可能把相关视频或未过滤干净的列表交给原生播放器。

2. **`/agent/repos/veil/desktop/lib/web_session.dart`（`open`，约 129–132 行）**  
   关窗后等待进行中的取样，上限 350ms，小于 `_stream` 的 1 秒超时。关窗瞬间的有效取样可能被丢弃，站点播放器无法切回原生播放。

3. **`/agent/repos/veil/desktop/lib/web_session.dart`（`_read`，约 255–270 行）**  
   等待迟到列表时，一次 `_stream` 失败就停止。页面稍慢或脚本偶发失败时，2.5 秒窗口被提前结束。

4. **`/agent/repos/veil/desktop/lib/web_session.dart`（`load`，约 187–197 行）与 `/agent/repos/veil/lib/reader.dart`（约 1070–1077 行）**  
   空源回退只在 `windows == true` 时启用。macOS/Linux 首次打开 MissAV 详情时，「重试原生播放」不会启动隐藏浏览器取样。提交说明写了三端重试，代码没有对齐。

5. **`/agent/repos/veil/lib/reader.dart`（约 1070–1077 行）与同文件 `resolveNative`（约 939–941 行）**  
   桌面重试是整页 `load(..., refresh: true)`。视频页 `keep` 为 false，会清掉当前页再转圈。它不会单独再取一次流。若失败原因是列表尚未出现，用户要再等一整轮读页；若失败原因是原生播放器拉流失败，重试仍可能拿到同一过期地址。

6. **`/agent/repos/veil/desktop/test/windows_playback_search_test.dart`**  
   播放相关用例全部使用假 `Webview`。搜索标签用例是 widget 测试，能锁住标题栏，但不能代替真机打开 MissAV。

### 4.2 验证、会话与 WebView2 配置

7. **`/agent/repos/veil/desktop/lib/web_session.dart`（`load`，约 187–193 行）与 `/agent/repos/veil/lib/catalog.dart`（`fetchPage`，约 507–508 行）**  
   桌面 `cookies()` 恒为 null。未标记会话时先 HTTP。MissAV 若返回 401/403/429/503，直接 `verify = true` 返回，Windows 也不会改走 WebView2。用户若上次验证成功但 `browserSite1` 尚未写入（要等一次真正可用的读页），重启后即使配置目录里还有 Cookie，也会再次看到「请完成站点验证」。Cookie 还在，路由却回到了无 Cookie 的 HTTP。

8. **`/agent/repos/veil/desktop/lib/web_session.dart`（`open`，约 136–138 行）**  
   验证窗或播放窗只要关闭，就把站点加入 `_sites`，不判断验证是否完成。这与“不从关窗推断成功”的注释一致：后续改走浏览器读取，若仍是挑战页，界面再提示验证。副作用是：用户立刻关窗，也会让后续请求改走隐藏浏览器，而不再走 HTTP。

9. **`/agent/repos/veil/desktop/lib/web_session.dart`（约 91 行）与 Windows 插件 `desktop_webview_window` 0.3.2 的 `windows/web_view.cc`**  
   Windows 会执行 Dart 回调，只允许 `siteOf(url)` 等于当前站。`siteOf` 只认 pornhub / missav。若验证主框架跳到 `challenges.cloudflare.com` 一类挑战域，导航会被取消，手动验证可能完不成。挑战若留在 MissAV 自己的地址上，则不受影响。这一点必须在真机上看 MissAV 实际跳转。

10. **同一回调在 macOS / Linux 验证窗上不起作用。**  
    插件 0.3.2 的 macOS `WebViewLayoutController.swift` 在通知 Dart 后一律 `decisionHandler(.allow)`，不读取返回值。Linux `webview_window.cc` 的 `DecidePolicy` 通知 Dart 后 `return false`，同样不拦截。`setOnUrlRequestCallback((s) => _site(s) == site)` 在这两端的可见窗口里只是空操作。用户可以离开目标站。目录读取用的是另一套原生视图：macOS `MainFlutterWindow.swift` 限制主框架，Linux `site_session.h` 限制导航，这两处是有效的。

11. **`/agent/repos/veil/desktop/macos/Runner/MainFlutterWindow.swift`（约 49–56 行）**  
    目录用的 `WKWebView` 创建后没有加入窗口层次，只设了 frame。离屏 WKWebView 对部分页面的媒体和脚本时机不稳定。再叠加必须用户操作才播放，隐藏取样更依赖页面是否主动请求 m3u8。

12. **`/agent/repos/veil/desktop/linux/runner/site_session.h`（`page_policy`）**  
    Linux 目录读取只允许当前站点 URI。挑战或第三方 iframe 若走顶层以外的策略，可能被忽略。验证窗走插件，限制反而更松。两端策略不一致。

13. **`/agent/repos/veil/desktop/lib/web_session.dart`（`_ensureAnchor`，约 61–74 行）**  
    隐藏锚点若被关掉，`_sites` 被清空。之后 Windows 重新变成 HTTP 读取。锚点窗口对用户不可见，正常不应被关；WebView2 进程退出时会出现这种回退。

14. **`/agent/repos/veil/desktop/lib/desktop.dart`（`verify`，约 186–191 行）**  
    `open()` 因缺少 WebView2、或 `denyCameraAndMicrophone` 要求运行时 ≥ 111 而失败时，会改开系统浏览器，并返回 false。阅读器提示外部验证不会同步。旧运行时上，应用内验证会直接不可用。

15. **`/agent/repos/veil/lib/catalog.dart`（约 216–224 行）与 `/agent/repos/veil/desktop/lib/web_session.dart`（`_document`）**  
    验证识别依赖 Cloudflare 常见节点、标题 `just a moment`、以及部分年龄验证结构。MissAV 若返回 200 和自定义验证页，可能既不标 `verify`，也解析不出列表，界面落到「暂无结果或页面结构已变化」。

### 4.3 播放

16. **`/agent/repos/veil/desktop/lib/desktop.dart`（`cookies` 返回 null）与 `/agent/repos/veil/lib/player.dart`（约 305–312 行）**  
    原生播放只带 Referer、MissAV 的 Origin、以及读页时记下的 User-Agent，不带 WebView Cookie。若 CDN 校验会话 Cookie，会出现“已经拿到 m3u8，原生仍失败”。站点播放器窗口自己带 Cookie，所以会出现站点能播、原生不能播。

17. **`/agent/repos/veil/desktop/lib/video.dart`**  
    `initialized` 要求宽高和时长都大于 0。HLS 若迟迟不报时长，界面会一直转圈，直到 `player.dart` 里 20 秒超时。错误被收成「媒体加载失败」，不区分网络、Cookie 和解复用。

18. **`/agent/repos/veil/lib/reader.dart`（`sitePlayer`，约 975–993 行）**  
    站点窗口关闭后若 `web.media` 为空，函数直接返回，空源页保持原样，没有说明是“没取到列表”还是“用户提前关窗”。

### 4.4 导航与设置

19. **`/agent/repos/veil/lib/reader.dart`（搜索，约 519–552 行）**  
    从首页标签搜索会 `push` 新的 `Reader`。这是原有行为。3.1.3 只保证打开搜索面板时首页标题不被换掉。搜索结果页的返回、前进仍依赖推入路由和 `forwardHistory`。

20. **`/agent/repos/veil/lib/adaptive.dart`（`DesktopButtons`）**  
    鼠标后退键调用 `Navigator.maybePop`。首页不能 pop 时不会退出应用。详情页会返回。这与标题栏 `isFirst` 判断是分开的，目前一致。

21. **`/agent/repos/veil/desktop/lib/desktop.dart`（`SettingsStore.set`）**  
    先写临时文件再 `rename`。当前 Dart 文档写明：目标文件已存在时会先删再替换，因此 Windows 上覆盖 `settings.json` 在文档层面成立。写入失败只 `debugPrint`，界面仍显示已改。磁盘满或目录只读时，重启会丢最近设置。

22. **`/agent/repos/veil/lib/session.dart`（`restoreSession`）与 `/agent/repos/veil/desktop/lib/desktop.dart`（`initialize`）**  
    只有顶层不是 Map 时才会把坏文件改名。`settings.json` 能解析，但 `prefs` / `history` 类型不对时，`jsonDecode` 或强制转换会在启动时抛错。没有第二层兜底。

23. **`/agent/repos/veil/lib/options.dart` 与 `/agent/repos/veil/lib/cache.dart`**  
    清理缓存只动列表、封面、预览，不动 WebView2 / WK / WebKit 的站点数据。README 已说明清缓存不会退出站点账号。设置页没有“清除站点验证会话”的入口；验证过期只能再手动做一次。

24. **`/agent/repos/veil/lib/reader.dart`（`schedule`，约 315 行）**  
    桌面端直接 return，列表自动预览不会跑。设置里仍有「自动预览」。桌面只保留悬停预览（`hover: host.desktop && autoplay`）。这更像产品取舍，但设置文案仍写“停止滑动后播放一个预览片段”，和桌面行为不符。

25. **`/agent/repos/veil/desktop/macos/Runner/Release.entitlements`**  
    已包含 sandbox 与 `network.client`，满足 WKWebView 出站。发布包仍是本地签名，未做 Developer ID 公证。这是构建说明里已写明的限制。

26. **`/agent/repos/veil/.github/workflows/windows.yml`**  
    3.1.3 提交跳过 CI。即便手动跑，workflow 也只构建 Windows，不覆盖 macOS。

## 5. 值得做的优化（按优先级）

1. **让 macOS / Linux 验证窗真正执行站点导航限制，并单独放行验证所需域名。**  
   现在 Windows 可能拦得过严（挑战域），macOS/Linux 则完全不拦。应在应用自己的窗口代理里做决定，不要假设插件会执行 Dart 回调。

2. **重启后若配置目录里仍有有效会话，应走浏览器读取，而不是先 HTTP 再 403。**  
   例如启动时探测 WebView 配置是否已有该站数据，或把“已打开过验证窗”与“已成功读页”分开保存。否则 Windows 配置复用会被 HTTP 短路掉。

3. **把 macOS/Linux 的 MissAV 空源详情也纳入隐藏读页取样。**  
   与 Windows 空源回退对齐后，「重试原生播放」在三端才是同一条路径。

4. **收紧 m3u8 归属。**  
   只接受主播放器 `currentSrc`/`src`，或主播放器发起的请求；相关推荐的 resource 记录不要进入候选。恢复“页面未离开当前条目”的同时，避免误播其它片子。

5. **关窗等待与脚本超时对齐，等待循环不要因一次失败就退出。**  
   关窗后的等待应接近 `_stream` 的 1 秒；2.5 秒窗口内应继续重试，直到超时。

6. **原生播放失败时区分“没有列表”和“列表请求失败”。**  
   前者引导站点播放器或验证；后者再刷新详情。现在桌面只有整页重试。

7. **确认 CDN 是否要 Cookie。若要，原生播放必须走与 WebView 相同的会话，或明确提示改用站点播放器。**  
   这是播放链路里最大的未验证缺口。

8. **macOS 目录 `WKWebView` 使用明确的离屏方案，或挂到不可见容器。**  
   减少未加入视图层次带来的加载差异。

9. **Windows 隐藏读页复用同一个 WebView，而不是每页创建再关闭。**  
   现在列表、翻页、详情都会新建隐藏窗口。锚点已能保住配置，但反复创建会增加 WebView2 启动成本，也拉长搜索和翻页。

10. **设置写入失败要能被用户看到；启动时对损坏的嵌套字段做与坏文件相同的隔离。**

11. **桌面设置文案与预览行为对齐，并提供清除站点会话的入口。**

12. **补真机或集成测试：Windows WebView2 配置复用、MissAV 验证后搜索翻页、未播放时能否取到主列表、macOS 验证窗跨站导航。现有单测继续保留，但不要当作播放已修好的证据。**

## 6. 不运行应用就无法核实的事项

本次环境没有 Flutter，也没有 Windows / macOS 桌面，因此下面这些只根据代码判断，没有实测：

- 3.1.3 的 `flutter test` 是否通过。
- Windows 上打开搜索面板后，标题栏是否确实保持 `Pornhub` / `MissAV`。
- MissAV 是否在未点击播放时就请求主 m3u8；2.5 秒和 250ms 轮询是否够用。
- 放宽取样后，是否出现播到相关视频或预览列表。
- 关窗后 350ms 等待是否会丢掉刚好完成的取样。
- Windows 验证时，主框架是否跳到 Cloudflare 或其它非 MissAV 域名，从而被导航回调取消。
- macOS / Linux 验证窗是否可以离开目标站。
- 手动验证后，搜索、筛选、翻页、详情是否共用同一 WebView2 / WK / WebKit 会话。
- 应用重启后，持久 Cookie 是否仍可用；会话 Cookie 是否必须重新验证。
- 拿到 `surrit.com` 或 MissAV 的 m3u8 后，media_kit 原生播放是否成功，是否缺 Cookie。
- 「重试原生播放」在 Windows 无会话、以及 macOS/Linux 无会话时的实际结果。
- 旧版 WebView2 在 `denyCameraAndMicrophone` 下是否无法创建验证窗。
- macOS 未加入窗口层次的 `WKWebView` 能否稳定跑完 MissAV 页面脚本。
- 设置连续保存、窗口位置恢复、无痕模式与站点会话并存时的实际表现。

先前项目记录里，Windows 3.1.2 构建曾停在「请完成站点验证」界面，说明验证入口本身能显示；那次记录不能代替 3.1.3 的播放与重试验证。
