# Changelog

## 4.4.2 Build 264 (2026-12-29)

### 修复与优化

- 将宿主偏好与最近使用记录元数据移至独立目录 `/var/mobile/Library/TrollFools/PluginMetadata/<bid>/`，避免污染共享的 `PersistentPlugins` 目录（修复在官方版或其他版本 TrollFools 插件列表中出现 `.inject-hosts.json` 和 `.inject-usage.json` 的问题）。
- 启动及读写时自动无损迁移并清理旧版本遗留在 `PersistentPlugins` 中的 `.inject-hosts.json` 与 `.inject-usage.json`（含并发加锁、CLI 无 `InjectorV3.main` 依赖及 root/mobile 权限自愈）。

------

## 4.4.2 Build 264 (2026-12-29) [EN]

### Fixed & Improved

- Moved host-preference and recent-usage metadata files out of the shared `PersistentPlugins` directory into `/var/mobile/Library/TrollFools/PluginMetadata/<bid>/`, preventing `.inject-hosts.json` and `.inject-usage.json` from appearing as disabled plug-ins in upstream or other TrollFools builds.
- Added automatic, thread-safe migration and cleanup of legacy `.inject-hosts.json` and `.inject-usage.json` files on launch and on demand, with root/mobile ownership self-healing and CLI safety.

------

## 4.4.2 Build 263 (2026-12-25)

### 修复

- 修复开启「仅显示已注入」筛选后列表仍显示未注入应用的问题（`@Published` 在 `willSet` 阶段同步触发过滤导致读取到旧状态）。
- 修复清空首页搜索关键词及插件列表首次筛选时可能读取旧过滤条件的问题。

------

## 4.4.2 Build 263 (2026-12-25) [EN]

### Fixed

- Fixed "Show Patched Only" filter still showing uninjected apps due to reading pre-mutation `@Published` state inside `willSet`.
- Fixed clearing the search keyword and initial plug-in list filtering potentially reading stale filter options.

------

## 4.4.2 Build 262 (2026-12-25)

### 新增

- **独立包名与新图标**：改用独立包名（`com.rexin.TrollFools`）与 URL Scheme（`trollfools-rexin`）支持与官方版共存，更换微信绿白主题图标并新增暗夜图标（支持跟随系统或手动切换）。
- **首页快捷操作**：应用行右侧边缘左滑可快速星标或打开应用，长按支持单应用便捷注入。
- **便捷注入增强**：规则编辑新增目录实时预览、扫描取消与一键选目录，历史日志重启不丢失。

### 优化

- **界面与手势**：重构应用操作页布局，字母索引移至右侧并柔和配色，全屏切栏增加右侧边缘保护区，提示条移至底部不遮挡导航栏。
- **流畅度与多语言**：应用列表、图标、插件开关与批量操作全面异步化，补全中/英/意/越多语言词条。

### 修复

- 修复替换非 `.deb` 插件崩溃、插件开关状态错乱、注入失败回滚误删与原插件丢失、自定义宿主无法推出等稳定性问题。

------

## 4.4.2 Build 262 (2026-12-25) [EN]

### Added

- **Coexistence & New Icons**: Switched to an independent bundle ID (`com.rexin.TrollFools`) and URL scheme (`trollfools-rexin`) to coexist with upstream, paired with new WeChat-green light/dark icons (auto or manual switch).
- **Home Quick Actions**: Swipe left from the right edge of an app row to Star or Open App; long-press for per-app Quick Inject.
- **Quick Inject Improvements**: Live folder preview, scan cancellation, 1-tap folder picker, and persistent history logs.

### Improved

- **UI & Gestures**: Redesigned the app action screen, moved the side index to the trailing edge in a neutral tone, added a right-edge protection zone for scope swipes, and anchored banners at the bottom.
- **Performance & Localization**: Moved list refresh, icon loading, plug-in toggles, and batch operations off the main thread; completed `en`, `zh-Hans`, `it`, and `vi` strings.

### Fixed

- Fixed non-`.deb` replacement crashes, plug-in toggle desync, broken injection rollback, custom-host ejection, and other stability issues.

------

## 4.4.2 Build 261 (2026-12-15)

### 新增

- **便捷注入**：支持为指定应用或全部应用配置本地 / iCloud / SMB 插件目录与文件名关键词（或通配符）规则，手动点击「检查并注入」即可自动识别新版本并支持单文件/多文件一次性批量注入。

### 优化

- 手势切换手感优化。

### 修复

- 修复偶发的应用详情页无法返回首页的 bug。

------

## 4.4.2 Build 261 (2026-12-15) [EN]

### Added

- **Quick Inject**: Configure local / iCloud / SMB plug-in folders and optional filename keywords (or wildcards) per app or across all apps; tap **Check & Inject** to detect new versions and batch-inject one or multiple plug-ins at once.

### Improved

- Refined horizontal swipe gesture feel when switching scopes.

### Fixed

- Fixed an occasional issue where the app detail page could not navigate back to the home list.

------

## 4.4.2 Build 260 (2026-11-29)

左右滑动切换顶部分段时，高亮和列表会更快跟上。

------

## 4.4.2 Build 260 (2026-11-29) [EN]

Switching the top scope bar with a horizontal swipe updates the highlight and the list sooner.

------

## 4.3 Build 253 (2026-04-23)

修复与 MachOKit 有关的一处断言崩溃。

------

## 4.3 Build 253 (2026-04-23) [EN]

Fixed an assertion crash related to MachOKit.

------

## 4.3 Build 246 (2026-04-16)

修复二次注入时可能误选已注入动态库作为目标 Mach-O 的问题。

### 修复

- 注入目标选取：修复追加注入时，上次注入的动态库可能被误选为注入目标的问题。  
  新增三层防御：从注入前备份读取原始 Load Commands 以还原真实依赖链；枚举阶段跳过 `.troll-fools.bak` 备份文件；通过备份差分精确识别并排除已注入的动态库。

------

## 4.3 Build 246 (2026-04-16) [EN]

Fixed an issue where re-injection could incorrectly select a previously-injected dylib as the target Mach-O.

### Fixed

- Target selection: Fixed re-injection potentially picking a previously-injected dylib as the injection target.  
  Added three-layer defense: read original load commands from pre-injection backup to restore the true dependency chain; skip `.troll-fools.bak` backup files during enumeration; use backup-diff to precisely identify and exclude previously-injected dylibs.

------

## 4.3 (2026-04-13)

本次版本聚焦于“动态加载框架兼容性”和“页面说明可理解性”，并包含插件管理流程调整与资源清理。

### 修复

- 注入兼容性：修复部分 Unity/运行时 `dlopen` 场景下无法命中可注入目标的问题。  
  当主程序静态链接交集为空时，改为回退扫描 `Frameworks/` 中可用 Mach-O（含一级目录下 `.dylib`）。
- 插件管理：调整“移除插件”流程，区分已启用与已禁用插件：  
  已启用插件执行卸载；已禁用插件执行标记清理，降低批量处理风险。

### 新增

- 高级选项：新增“启用兼容模式回退”开关（默认开启），可控制是否在无静态链接命中时启用回退候选。
- 结果页提示：当本次注入通过兼容模式完成时，在“已完成”下方显示额外提示。

### 优化

- 候选筛选：回退候选新增过滤，排除 `libswift*` 与已忽略注入相关动态库/框架，并统一大小写处理。
- 诊断日志：增强 Mach-O 扫描日志，输出候选数量、文件大小、加密/不可读统计与最终选择结果，便于定位“无可用目标”问题。
- 设置说明：优化高级选项页面结构与说明文案，减少非技术用户理解成本。
- 广告与资源：移除内置广告位 `Letterpress` 及相关本地化词条/图标资源；更新营销图素材。

### 本地化

- 更新 `en/zh-Hans/it/vi` 词条，补充兼容模式与设置说明相关文案，并清理移除条目对应文案。

------

## 4.3 (2026-04-13) [EN]

This release focuses on dynamic-framework injection compatibility and clearer user guidance, plus plugin-management flow adjustments and resource cleanup.

### Fixed

- Injection compatibility: Fixed cases (notably Unity/runtime `dlopen` flows) where no injectable target could be selected.  
  When the static-link intersection is empty, TrollFools now falls back to scanning eligible Mach-O files under `Frameworks/` (including top-level `.dylib`).
- Plugin management: Updated plugin removal flow to handle enabled vs disabled plugins separately:  
  enabled plugins are ejected, while disabled plugins are cleaned via desist/marker path handling.

### Added

- Advanced Settings: Added **Enable Compatibility Fallback** (default ON) to control fallback candidate behavior when no static-link match is found.
- Result-page notice: Added a subtitle under **Completed** when injection succeeds through compatibility fallback.

### Improved

- Candidate filtering: Fallback candidates now exclude `libswift*` and ignored injection-related dylib/framework names, with consistent case-insensitive handling.
- Diagnostics: Expanded Mach-O scan logs with candidate counts, file sizes, encrypted/unreadable stats, and final target selection.
- Settings clarity: Refined Advanced Settings layout and explanatory copy for better non-technical readability.
- Ads/assets: Removed built-in `Letterpress` ad entry and related localization/icon assets; refreshed marketing artwork.

### Localization

- Updated `en/zh-Hans/it/vi` strings for compatibility-fallback and settings guidance, and removed strings for deleted entries.
