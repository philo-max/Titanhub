# Changelog

All notable changes to **Titanhub** are documented in this file.

## [1.1.8] - Unreleased (Android `1.1.8+33` / Desktop `1.1.8`) — 安全与稳定性更新（草稿）

> 本版聚焦 v1.1.7 发布后源码审计的安全和稳定性问题。

### Security
- **Web API 地址不再可被外部链接篡改（P0）**：`getApiBase()` 移除了 `?apiBase=` URL 参数覆盖（此前还会写入 sessionStorage 在整个会话内持续生效）与 `window.__TITANHUB_API_BASE__` 全局覆盖。API 地址现在只来自可信的 Electron preload 桥接、构建期 `NEXT_PUBLIC_API_URL` 或默认回环地址；桌面端也不再向加载 URL 追加 `apiBase` 查询参数。避免恶意链接把登录凭据、JWT 与同步数据导向攻击者服务器。
- **云端插件管理改为管理员专属（P0）**：插件的安装/覆盖/启停/删除（含市场安装接口）此前任意登录用户可用，现云端模式下仅管理员可操作，读操作不变。`users` 表新增 `role` 字段（迁移 `0003_add_user_role`）；管理员由可信维护者根据已核验用户 UUID 在数据库中赋予；公开注册不会凭用户名提升权限。桌面本地模式（本机启动令牌）不受影响，仍可管理自己的插件。

### Fixed
- **Android 正式签名接线（P0）**：release 构建不再写死 debug 签名。存在 CI 环境变量（`ANDROID_KEYSTORE_PATH` 等）或本地 `key.properties` 时使用正式 release 签名，否则回退 debug 并打印醒目警告。新增 `docs/android-signing.md`（密钥生成、GitHub Secrets 配置与升级迁移）。正式标签发布不得降级为测试签名。

### Stability / engineering
- 云端同步使用来源、类型、作品及用户的完整标识，旧重复数据保留恢复记录；插件保存失败不再返回假成功。
- 移动 Venera 来源新增独立运行 isolate、超时隔离、DNS/连接地址校验与逐跳重定向检查，私网来源需要明确授权；Android/Linux 原生中断与内存限制须通过真机/CI 验证，其他平台暂不声称完整沙箱。
- 桌面弹幕使用本地 SQLite，历史模拟弹幕从展示和统计中排除；前端等待写入确认。
- Docker 自动迁移与健康检查、PR/Flutter 测试门槛及 Android 正式标签签名失败关闭。
- 官网源码、实际发布下载链接及第三方许可边界整理。未经授权验证的规则仍为正式发布阻塞。

### Notes
- **一次性迁移警告**：首个正式签名的 APK 与此前所有 debug 签名构建签名不同，Android 用户需先在旧版 WebDAV 同步并验证可恢复；插件配置、下载、凭据无法通过 WebDAV 备份，不能假设卸载后都能恢复。确认备份后再决定是否卸载旧版、安装新版；此后同一密钥签名的版本可正常覆盖升级。详见 `docs/android-signing.md`。
- 正式包证书与覆盖升级尚需验证；不得在验证完成前把草稿称为已正式发布。

---

## [1.1.7] - 2027-01-01 (Android `1.1.7+32` / Desktop `1.1.7`)

### Changed
- Next.js 16、Electron 45、Tailwind CSS 正式版、ESLint flat config 与依赖统一升级。
- 我的追踪与收藏标题封面本地缓存，同步失败不再隐藏整个书架。

### Fixed
- Windows Electron standalone 依赖打包路径调整，修复安装后的模块缺失。

### Release
- [v1.1.7](https://github.com/philo-max/Titanhub/releases/tag/v1.1.7) 包含 Windows Electron EXE、Android APK、Windows Flutter ZIP、未签名 iOS IPA。
- [发布流水线](https://github.com/philo-max/Titanhub/actions/runs/53132344567) 成功；构建成功不等于全部真机兼容性已验收。

---

## [1.1.6] - 2026-12-15 (Android `1.1.6+31` / Desktop `1.1.6`)

### Fixed
- **小说源配置进源中心**：修复源中心「小说源配置」仍显示「即将支持」的问题，现可查看已安装小说源数量、进入配置页启停内置/自定义小说源、卸载小说源，并可直接粘贴导入 Legado JSON 书源。
- **网络路由优化**：`MainlandDohProxy` 新增胜出路由缓存（3 分钟 TTL）与 DoH 优选节点记忆；IPv4 优先并在 2.5 秒快速超时后回退，避免黑洞连接长时间挂起；Fake-IP 不可达时自动回落 DoH；启用 `TCP_NODELAY`，降低高延迟出口的握手抖动。

### Notes
- 本版 GitHub Release 仅提供 Android arm64 APK（`Titanhub-1.1.6-arm64-v8a.apk`）；桌面端版本号同步至 1.1.6，但未发布新的 Windows 安装包（最新 Windows 安装包仍为 1.1.2）。

---

## [1.1.5] - 2026-12-15 (Android `1.1.5+30` / Desktop `1.1.5`)

### Fixed
- **哔哩轻小说镜像故障切换**：正文页超时无法阅读时，自动在官方镜像（`bilinovel.com` / `w.linovelib.com` / `linovelib.com`）间切换，并补齐 `#acontent` 正文容器解析与完整浏览器请求头。

### Added
- **新增 4 个 Kazumi 番剧源**：同步上游 KazumiRules 的 cyfz、Fantuan、xzh、zakoway，内置番剧源扩充至 22 个。

### Notes
- 本版 GitHub Release 仅提供 Android arm64 APK；未发布新的 Windows 安装包。

---

## [1.1.4] - 2026-12-15 (Android `1.1.4+29` / Desktop `1.1.4`)

### Added
- **首页「换一批」与下拉刷新**：番剧、漫画、轻小说首页均支持真实翻页轮换（Bilibili PGC、Bangumi、MangaDex、哔哩轻小说均支持多批）。
- **发现榜单扩充**：新增国创榜、完结神作，以及 MangaDex 最新更新/高分佳作/中文汉化、角川文库/MF文库J/异世界等轻小说分类。
- **题材快捷标签**：三端补齐高频题材标签；免登录漫画源自动前置，并标注需要配置的源。
- **继续观看**：番剧首页新增基于本地进度的「继续观看」横向进度条（依托 SQLite v4 索引）。

### Notes
- 本版 GitHub Release 仅提供 Android arm64 APK；未发布新的 Windows 安装包。

---

## [1.1.3] - 2026-12-15 (Android `1.1.3+28` / Desktop `1.1.3`)

### Changed
- **本地数据库性能**：SQLite/Drift 启用 WAL 模式与性能 Pragmas，Schema 升级至 v4 并新增索引（新增 `getRecentTracking` 查询）。
- **播放器本地配置**：新增本地配置驱动的播放调优（`LocalPlaybackConfig`），并为 ASS 字幕增加安全边距与字体兜底。

### Fixed
- **硬解自动降级**：MediaCodec / HEVC Profile 8 / Dolby Vision 硬解失败时自动降级软解。
- 修复 Windows 跨盘 Kotlin 增量编译报错。

### Notes
- 本版 GitHub Release 仅提供 Android arm64 APK；未发布新的 Windows 安装包。

---

## [1.1.2] - 2026-11-22 (Android `1.1.2+27` / Desktop `1.1.2`)

### Fixed
- **JM / Venera 漫画网络通道与代理兼容**：重构 `MainlandHttpOverrides` 与 `MainlandDohProxy`，优先尊重系统 HTTP 代理（`findProxyFromEnvironment`）及 VPN/TUN Fake-IP 网段（`198.18.0.0/15`），仅在系统连接失败时回退大陆 DoH（`223.5.5.5` / `1.12.12.12`），解决与 Venera 同环境下境外漫画源无法打开的问题。
- **JM / Venera 反混淆图片加载（`modifyImage`）**：
  - 修复 `VeneraImageProxy` 拼接脚本时缺少分号引发的 JS ASI `TypeError: not a function`（此前导致章节图 502 裂图）；
  - 修复 `package:image` v4 `compositeImage` 未传 `dstW`/`dstH` 导致切片纵向拉伸重影的问题；
  - 统一 `sendMessage` JSON 序列化并将图片解码/拼图/编码迁移至后台 `Isolate.run`，主线程串行 QuickJS 仅记录切块指令，彻底消除卡顿与并发崩溃，同时对同图请求去重。
- **Accept-Encoding 兼容**：在 `VeneraHost`、`VeneraSource`、`VeneraImageProxy` 统一移除 `Accept-Encoding` 中的 `br`/`zstd`，交由 Dart `HttpClient` 自动协商 `gzip` 解压，修复部分 CDN 返回 `zstd`/`br` 导致的解析失败。
- **全漫画源封面请求头（`onThumbnailLoad`）**：在 `venera_shim_bridge` 接入 `onThumbnailLoad` 并在发现页、搜索结果页、详情页透传 `httpHeaders`，覆盖 JM、漫画柜、漫画人、GoDa、nhentai、ehentai、hitomi 等 16 个依赖 Referer 的 Venera 漫画源。
- **小说阅读与书源**：
  - 持久化小说阅读偏好（主题、滚屏/翻页模式、字号、行距、字体）及自定义 Legado 书源（`legado_sources.json`）；
  - 新增「上一章 / 目录 / 下一章」快捷导航、翻页边缘切章、目录抽屉自动定位、章节内 `[IMG:url]` 插图渲染与加载失败重试；
  - 清理哔哩轻小说（Linovelib）无效 UI 标签、修复多页正文拼接与封面绑定、修复 Legado 相对目录/章节 URL 解析；
  - 优化小说页顶部「+ 导入书源」布局与漫画/小说章节卡片图标。

### Added
- **番剧权威榜单**：接入 Bilibili PGC 大陆直连高清榜单（热门榜 / 高分榜 / 新作榜 / 每日新番）。
- **详情页自动匹配可用源**：在详情页自动探测并展示可播放/可读的聚合来源栏。
- **桌面客户端同步**：`titanhub-desktop` 版本同步至 `1.1.2`，`titanhub-server` 生产包同步更新。

---

## [1.1.1] - 2026-11-21 (Android `1.1.1+19` ~ `1.1.1+24`)

### Added
- **全链路源健康巡检**：升级为 `search -> getChapters -> getImages/getVideoUrl` 端到端探针。
- **书架与历史管理**：支持书架/历史记录长按删除与清空历史。
- **标签搜索与跳转**：适配 Venera `categoryComics` 标签路由与详情页标签点击直达搜索（含成人源）。
- **小说模块**：新增内置大陆直连哔哩轻小说源（`LinovelibSource`）与 Legado JSON 书源导入运行器。
- **大陆直连通道**：新增 `MainlandDohProxy`、Bangumi 大陆直连镜像（`api.bgmapi.com`）与 Kazumi 风格三列动漫排行界面，隐藏影视占位模块。

---

## [1.1.0] - 2026-11-19

- 移动端多 Tab ACG 聚合门户（动漫 / 漫画 / 书架 / 源中心）、本地 QuickJS Venera/Kazumi 源运行时与 WebDAV 跨端同步验收版。
