# 开发指南

## 环境

Flutter `3.47.9`、Dart `3.12+`、Go `1.24.1+`、Python `3.10+`。

- Android：JDK 17、SDK 36、NDK `28.2.13676358`
- Windows：Visual Studio C++ 桌面组件、MinGW-w64 x64、Inno Setup 6.5+（`winget install JRSoftware.InnoSetup`）
- iOS：macOS、完整 Xcode、CocoaPods
- macOS：完整 Xcode、CocoaPods，打 dmg 需 `pip install dmgbuild Pillow`；`xcode-select` 指向 Command Line Tools 时 `build_macos.py` 会自动改用 `/Applications/Xcode*.app`，也可以在系统层面执行 `sudo xcode-select -s`
- Linux：Ubuntu 22.04（或兼容 glibc 2.35 环境）、`clang`、`cmake`、`ninja-build`、`pkg-config`、`libgtk-3-dev`、`libepoxy-dev`、`libjson-glib-dev`、`libx265-dev`、`libvidstab-dev`、`libxvidcore4`、`patchelf` 及 `appimagetool`；从源码编译 `libmpv` 时另需 `nasm`、`libva-dev`、`libdrm-dev`、`libasound2-dev`、`libpulse-dev`、`libssl-dev`、`libfribidi-dev` 与 `pip install -r native/linux_mpv/requirements.txt`

构建脚本对子进程默认设置 `GOPROXY=https://goproxy.cn,direct`、`GOSUMDB=off`，同名环境变量可覆盖。

## 调试运行

本仓库不含任何站源代码。仓库站源是运行时加载的 JS 模块，调试时把模块文件夹放进数据目录的 `modules` 下（见[站源模块](#站源模块)）；仓库里的 `native/module_example/jsexample` 是只返回假数据的示例模块，不访问网络、不能播放，用来调试界面。

Flutter 运行前必须先编译对应平台 / 架构的 Go 核心：

~~~sh
python3 scripts/build_native.py --platform android --abi arm64-v8a
flutter pub get --enforce-lockfile
flutter run
~~~

## 出包

~~~sh
python3 scripts/build_android.py
python3 scripts/build_android.py --abi arm64-v8a
python scripts/build_windows.py
python3 scripts/build_ios.py
python3 scripts/build_macos.py
python3 scripts/build_linux.py
python3 scripts/build_ios.py --core-only [--simulator]
python3 scripts/build_ios.py --export-options /path/to/ExportOptions.plist
~~~

产物在 `dist/android`、`dist/windows`、`dist/ios`、`dist/macos`，以 `guoapp-` 开头。Android 按 ABI 生成标准 APK（`*-<abi>.apk`），可用 `--abi` 指定架构。Windows 同时出便携 zip 和 Inno Setup 安装包（`windows/installer/setup.iss`，简体中文语言文件取自 Inno Setup 官方仓库），安装包以包名为 AppId，默认装到 `%LOCALAPPDATA%\Programs\<包名>`，安装时可提权改为所有用户，卸载窗口先显示「卸载选项」页（插在卸载进度窗口里），勾选「同时清除本地数据」才删除 `%APPDATA%\<包名>`（含默认下载目录），默认保留；静默卸载不删。缓存目录 `%LOCALAPPDATA%\<包名>` 卸载时总是删除。macOS 出 arm64 + x86_64 通用 dmg；dmg 的安装窗口（背景图、图标位置、隐藏工具栏）由 `dmgbuild` 写入 `.DS_Store`，打包机需要 `pip install dmgbuild Pillow`，没装时会退回普通镜像并提示。默认 ad-hoc 签名，从网络下载的 dmg 在其他 Mac 上首次打开会被 Gatekeeper 拦一次（右键「打开」，或执行 `xattr -dr com.apple.quarantine /Applications/WYKDJ.app`）。有 Developer ID 时用 `package_release.py --platform macos --identity "Developer ID Application: ..."` 重新打包并公证，才能免掉这一步。本机 Android 签名读 `android/key.properties`（不入库）。

其他脚本：`generate_brand_assets.py` 从 `brand_icon.svg` 生成各平台图标；`clear_app_data.py`、`clear_catalog_cache.py` 清理 Windows 上的应用数据和剧库缓存。

### Android 和 Windows 自测包

仓库所有者可在 Actions 中手动运行 **Build Android and Windows test packages**，选择目标分支、平台和 Android 架构。只有所有者可以触发构建或重跑。公开仓库的自测包不内置站源，构建日志和产物对外可见。

Android 自测包沿用独立的 WYKDJ 签名。请在仓库的 **Settings → Secrets and variables → Actions** 中配置以下三项。

- Secret `WYKDJ_ANDROID_KEYSTORE_BASE64`：固定 PKCS#12 密钥库文件的 Base64（不换行）。密钥别名为 `wykdj`。
- Secret `WYKDJ_ANDROID_KEYSTORE_PASSWORD`：密钥库和私钥共用的密码。
- Variable `WYKDJ_ANDROID_CERT_SHA256`：签名证书的 SHA-256 指纹，去掉冒号后为 64 个十六进制字符。可用 `keytool -list -v -keystore /path/to/wykdj.p12 -alias wykdj` 查看。

缺少签名配置或证书校验失败时，Android 作业不会上传 APK。妥善离线备份密钥库和密码，后续构建继续使用同一把密钥，不要每次重新生成。使用临时调试证书的旧包无法被第一个固定签名包覆盖。切换前先从「设置 → 备份」导出备份，并另行保存需要保留的视频。ZIP 备份包含站源清单和脚本，JSON 备份只有站源清单。两种格式都不包含缓存或视频。

## 检查与测试

~~~sh
dart format --output=none --set-exit-if-changed lib test
dart analyze --fatal-infos lib test
flutter test --dart-define=DISABLE_REMOTE_IMAGES=true
flutter test --dart-define=DISABLE_REMOTE_IMAGES=true --dart-define=ONLY_HONGGUO=true   # 模拟只装了红果
cd native
go test -race ./...
~~~

Flutter 测试一律带 `DISABLE_REMOTE_IMAGES=true`，避免加载站源图片。测试只覆盖数据兼容、权限和逻辑层，界面改动不写测试；公共假仓库在 `test/support/`。

## 架构

Flutter 界面 + Go 原生核心。站源请求、解析、签名、缓存、下载调度和播放代理都在 Go 里完成，Dart 只负责界面、播放器和本地用户数据。

- **FFI**：`native/bridge` 以 `-buildmode=c-shared` 只导出 `DuanjuRequest(json) -> json` 与 `DuanjuFree`。`lib/core_bridge.dart` 的 `NativeRepository` 把每次调用编码成 `{"action": ...}`，在 `Isolate.run` 中调用；Go 侧在 `native/core/app_runtime.go` 的 `NativeRequest` 里按 action 分派。新增能力两端都要改。Android 与 Windows 动态加载（`libduanju_core.so` / `duanju_core.dll`）；iOS 与 macOS 改成 `-buildmode=c-archive` 静态库（`ios/DuanjuCore`、`macos/DuanjuCore`）链进主程序，Dart 侧用 `DynamicLibrary.process()` 查符号，避免 dylib 的签名与库校验问题。
- **Go 核心**：`native/core` 是运行时。站源模块由 `module_loader.go` 读取清单并注册，`module_script.go` 用 [goja](https://github.com/dop251/goja) 执行并适配成内部的 `Provider` 接口。`app_*.go` 运行时与业务（目录缓存、下载、弹幕、存储、设置），`network_*.go` HTTP 客户端、DNS、CDN、限流。`app_stream.go` 在本机起播放代理，重写 HLS playlist、透传 Range，并处理带密钥的媒体。
- **Flutter**：界面在 `lib/ui/`（按页面分子目录，入口 `lib/main.dart` → `lib/ui/app.dart`），逻辑层平铺在 `lib/`，状态管理只用 ChangeNotifier。
- **播放与下载**：播放器用 [media_kit](https://github.com/media-kit/media-kit) / libmpv；每集下载完由 [FFmpegKit min-gpl](https://github.com/sk3llo/ffmpeg_kit_flutter)（含 GPL 媒体组件）转成单个 mp4，只换封装、不重新编码，不参与正常播放。
- **本地数据**：存储格式须兼容旧版。本地快照遇到未知键会整体报错，新增设置若要兼容旧版须存为快照外的独立键。

## 目录结构

| 目录 | 内容 |
| --- | --- |
| `lib/ui` | 界面：主题、导航壳、各页面、播放器、公共组件 |
| `lib` | 逻辑层：FFI、站源目录、播放、下载、本地存储与用户 |
| `native/core`、`native/bridge` | Go 运行时（缓存、下载、播放代理）及 C ABI |
| `native/module_example` | 示例站源模块（假数据，不访问网络） |
| `android`、`windows`、`ios`、`macos` | 平台工程与资源 |
| `packages/media_kit_libs_windows_video` | 本地覆盖的 Windows 媒体依赖插件 |
| `scripts` | 构建、图标生成与数据清理脚本 |
| `test` | 逻辑层测试 |

## 站源模块

站源是运行时加载的 JS 模块，当前支持模块接口第 `1` 版与第 `2` 版（清单里的 `api` 填 `1` 或 `2`，使用 `dynamicHosts` 等第 2 版能力须填 `2`）。

- `detail` 返回的每个分集可选填 `introSeconds`（从起点算的片头终点）和 `outroSeconds`（从终点倒推的片尾长度），单位为整秒。仅接受 1 至 180 秒的站源标记。整剧规则和站源标记在不足 15 秒或合计跳过超过一半时长的分集上不生效。
- `resolveMedia` 的返回值或各条 `variants` 可选填 `"preview":{"url":"https://cdn.example.com/ep1.jpg","columns":8,"rows":8,"intervalMs":2000}`。分镜从 0 秒开始按行从左到右排列，间隔单位为毫秒，省略或为 0 表示按总时长等分。主线路配置可由未声明分镜的变体复用。请提供元数据中已有的地址，避免在解析阶段下载图片。
- 分镜图须为模块允许的公网 HTTPS 直链 JPEG，无需额外请求头，不跟随重定向。最多 128 KiB，每边不超过 2048 像素，总像素不超过 1,572,864。行列分别不超过 16，合计不超过 100 格，宽高须能整除列数与行数，单格宽高至少 8 像素。
- 位置：数据目录下的 `modules/<模块标识>/`，应用启动时加载。Windows 的数据目录是 `%APPDATA%\<包名>`，便携版是程序旁的 `userdata`。
- 文件：`manifest.json` 与 `main.js`，写法参照 `native/module_example/jsexample`。
- 安装包：zip，`manifest.json` 和 `main.js` 放在根目录或唯一的一层文件夹里，其余文件忽略，整包不超过 8 MB。在「模块」页里从文件或地址安装，同一标识覆盖旧版本，标识或别名与其他站源重复时拒绝安装；安装和卸载不用重启。
- 本地导入：单站源 ZIP 和多源 ZIP 两个入口都支持多选。一次最多选择 400 个文件，合计最多预览 400 个候选项。按文件顺序校验和安装；跨包重复标识的站源均不可选，取消或切换用户时回收暂存包。
- 多源 ZIP：用「模块 › 手动 › 导入多源 ZIP」选择，支持同包内的模块文件夹和一层单模块 ZIP，外包最多 64 MiB、400 个候选站源。预览时校验各候选，重复标识不允许勾选，未选中的模块不会安装。
- 在线订阅源由用户在「模块 → 在线仓库 → 订阅源」添加。可填 HTTP(S) 索引链接或 GitHub 文件链接，后者转换为 raw 地址。具体分支地址依次尝试原始地址、jsDelivr 和 GitHub 代理镜像。仓库主页读取 `HEAD/index.json`，跳过 CDN 镜像。订阅写入 `module-repositories.json` 并随备份恢复，删除订阅保留已安装模块。
- 索引使用 `{"format":1,"modules":[...]}`，可选 `name` 和以索引为基准的 `baseUrl`。同一订阅源的同标识条目优先取客户端支持的最高 `api` 槽位，同槽位取较新版本。跨订阅源依次按版本、订阅优先级、`api` 选择。
- JS 索引条目支持 `repo` + `tag`，按标签下载 `manifest.json` 与 `main.js`，并用对应的 `sha256` 映射校验。可选 `path` 仅对 `repo` + `tag` 生效，省略或为空时使用仓库根目录；非空时为相对子目录路径，以 `/` 分隔，各段仅允许 `[A-Za-z0-9._-]` 字符且不能为 `.` 或 `..`，不允许空段、开头或结尾的 `/`，总长最多 256 字节。填写 `path` 后，`sha256` 的键名仍为 `manifest.json` 和 `main.js`。未声明 `version` 时从标签取得版本。也可用 `packageUrl`（别名 `url`）或 `manifestUrl` + `entryUrl`，这两种格式需填写 `version`（`X.Y.Z`）且支持相对地址。ZIP 用 `sha256` 字符串校验整包，散文件用以 `manifest.json`、`main.js` 为键的哈希映射。
- 订阅资源有 SHA-256 且存在多个候选地址时，首选地址 800 毫秒未返回成功响应头可加发一路请求，按摘要校验后选用。无摘要时保留原顺序。批量安装最多同时准备两项，按选择顺序逐项写入；低功耗时串行准备。
- 内置模块：`build_native.py` / `build_ios.py` 把 `--bundle <模块目录>`（可多次指定）和环境变量 `BUNDLED_MODULES`（逗号分隔）里的模块复制到 `native/core/bundled/`（相对路径以仓库根目录为准），由 Go 以 `go:embed` 打进核心；该目录除 `.gitkeep` 外不入库，每次出包前清空重建。应用启动时，未安装或内置版本更高的内置模块写入数据目录的 `modules/`，用户卸载过的不再自动安装（记在 `modules/.bundled-removed.json`），模块商店在「内置」里照常列出，从安装包内的副本安装，索引读不到时也能装；索引里也有同一模块时，「在线仓库」另列一项，从索引下载，已安装模块按两者中较高的版本提示更新。官方包内置红果，来自私有仓库 guoapp-modules/hongguo，CI 用 Secret `HONGGUO_DEPLOY_KEY`（只读部署密钥）检出到 `bundled-modules/hongguo`。Android / Windows 自测包默认不内置站源。私有仓库可配置同名 Secret 后手动勾选 `bundle_hongguo`。只打 Android ARM64 时，将 `platform` 设为 `android`、`android_abi` 设为 `arm64-v8a`。
- 内置模块由安装包版本更新，不再从独立云端接口热更新；用户可通过在线订阅源检查已安装站源模块更新。
- 清单：`id`（小写字母、数字、`_`、`-`，最长 32 个字符，须与文件夹同名）、`name`、`version`、`description`、`runtime`（只支持 `js`）、`api`（支持 `1` 或 `2`）、`adult`（必填，是否限制级内容，`true` 或 `false`）、`hosts`（允许请求的静态域名，`*.example.com` 匹配子域名）、`dynamicHosts`（可选，需 `api: 2`，支持 `discovered` 导航页背书模式与 `script` 脚本注册模式：`mode`、`sources`（`discovered` 必填，支持域名、`*.suffix` 或精确 `https://` URL 前缀，且须已被 `hosts` 覆盖）、`max`（默认 `4`，上限 `8`）、`httpsOnly`（默认 `true`）、`includeSubdomains`（默认 `false`））、`capabilities`（可选能力，见下表）、`rankings`（榜单列表，每项 `id`、`name`、`description`）。`mediaAuthPaths`（声明 `mediaAuth` 时必填，见下表）。其余可选字段对应站源描述：`allowEmptyCatalog`、`group`、`groupName`、`entryName`、`skipVipPrompt`、`aliases`、`hostSuffixes`、`baseUrl`、`noHostRotation`、`keepDetailEpisodes`、`continuousFeed`、`browserFingerprint`。
- 入口：`main.js` 是 CommonJS，用 `module.exports` 导出 `categories(force)`、`catalogPage(page, category)`、`detail(sourceId)`、`resolveMedia(task)`，以及可选的 `validCategory(category)`。`categories` 只取到部分分类时返回 `{ items, incomplete: true }`，应用稍后会重取；`catalogPage` 和 `search` 返回 `{ items, hasMore, warning }`，有剧集又有 `warning` 时作为提示显示。函数必须同步返回，不能是异步函数。需要用户登录时抛出带 `loginRequired = true` 属性的 `Error`。
- 内容分类：`categories(force)` 返回 `[{ id, name, children? }]`，也可用前述 `items` 包装。`children` 是可选的二级分类数组，每项为 `{ id, name }`，不再往下嵌套。接口 `1` 和 `2` 都可用；旧客户端忽略 `children`，所以父分类也要能独立列出内容。搜索分类仍为单级。
  - 顶层「全部」传空字符串，二级「全部」传父分类 `id`，点子分类直接传子分类 `id`。`validCategory(category)` 及 `catalogPage(page, category)` 应同时支持父、子标识。不要手动添加「全部」。
  - 父子 `id` 在同一站源内须唯一，最长 128 字节，不含首尾空白、`|`、`/`、反斜杠、NUL、回车或换行，避开 `app:`、`local:` 前缀。不同父分类下可使用同名子分类。分类结构变更时更新模块 `version`，使旧分类缓存失效。
  - 示例：`[{ id: "movie", name: "电影", children: [{ id: "movie_action", name: "动作" }] }, { id: "tv", name: "电视剧" }]`。可运行版本见 `native/module_example/jsexample/main.js`。
- 分集：`detail` 返回的分集可带 `mediaType: "audio"` 标明是音频，播放时显示封面并隐藏画面比例；未声明时，文件只有音轨也按音频处理。多数分集的 `title` 不是「第 N 集」这类序号时，选集改为单列显示标题。
- 能力：声明后才会调用对应的函数。

  | 能力 | 导出函数 |
  | --- | --- |
  | `search` | `search(page, query)` |
  | `account` | `account(command, payload)`：`command` 为空返回 `{ loggedIn, name, hint?, registerUrl?, captcha?, guest?, fields? }`（省略 `fields` 时默认 `identifier` + `password`；`fields` 每项含 `key`、`label`、`type`（`text`/`password`/`url`/`multiline`）、`required`、`hint`、`maxLength`；`captcha` 为 `slider` 时走滑块验证并调用 `command: "captcha"`；`guest: true` 且未登录时，启用模块后使用本机 `installId` 注册，账号已存在或注册后未登录时再登录，只有声明 `captcha: "slider"` 时才请求滑块验证）；`command: "login"` / `"register"` 接收表单字段（滑块模式附带 `captchaId` 与 `track`）并返回 `{ loggedIn, name }`；`command: "logout"` 退出登录并返回 `{ loggedIn: false, name: "" }` |
  | `suggestions` | `suggestions(query)`，数组元素可为字符串或 `{ text: "联想词" }` |
  | `recommendations` | `validRecommendation(genre, cursor)`（参数无效时抛错）、`recommendations(genre, cursor, seen)`，返回 `{ items, cursor, hasMore }` |
  | `danmaku` | `danmakuIds(task)`，返回 `{ series, video }` 或 `null`；`danmaku(series, video, startMs, durationMs)` |
  | `devices` | `devices(register)`，返回是否就绪 |
  | `rankings` | `rankingPage(boardId, page)`，返回 `{ items: [{ rank, drama, metric }], hasMore, totalPages, updatedText }` |
  | `seasons` | `seasons(sourceId)`，返回 `[{ number, drama }]` |
  | `cover` | `coverAddress(drama, sourceId)`，返回封面地址 |
  | `coverDecrypt`（需 `api: 2`） | `coverDecrypt(address)`，返回单条规则、最多 4 条规则的数组或 `null`；规则的 `type` 支持 `aes-cbc`（十六进制 `key`/`iv`，`padding` 默认 `pkcs7`）、`aes-ecb`（十六进制 `key`，`padding` 默认 `none`）、`xor`（十六进制 `key`，可选 `limit`，0 表示整图）和 `text-xor`（1 字节十六进制 `key`，可选 `limit`，默认 `4096`） |
  | `metadata` | `needsExtraMetadata(drama)`、`extraMetadata(drama, sourceId)`，返回要合并的剧集字段（`id` 须与原剧相同）或 `null` |
  | `catalogState` | `catalogState()`、`restoreCatalogState(state)`，状态由应用随目录缓存保存 |
  | `mediaAuth` | `mediaAuthorization(address, referer)`，返回 `{ header, value }`，附加到清单域名下、路径以 `mediaAuthPaths` 某项开头的媒体请求上；`rejectMediaAuthorization(address, value)` 在该凭证被站点拒绝时调用，随后重取一次 |

- 宿主：全局对象 `host` 提供：
  - 标识：`source`、`dramaId(sourceId)`、`chapterId(sourceId, key)`。
  - 网络：`fetch(request)`、`fetchText(request)`、`fetchPlaylist(request)`、`resolveRedirects(urls)`（并发 `HEAD` 解析短命跳转地址，跳过限流器，跨域名重定向只校验并返回 `Location` 不追打外部目标，单次上限 512 条，失败项保留原地址）、`reserve({ url, lane, background })`（先占限流名额，返回的 `ticket` 传给 `fetch`，用于签名里带时间戳的请求）、`retries()`、`maxPages()`、`sleep(ms)`。`fetch` 响应带 `url`（最终响应地址），`acceptStatus` 列出按正常响应返回的错误状态码（响应体须是 JSON），`noRedirect: true`（仅 `api >= 2`）禁用重定向并将 3xx 原样返回。`fetch` 和 `reserve` 抛出的错误带 `backoff`（站点要求暂缓）和 `oversized`（响应过大）属性，`fetch` 的错误还带 `status`、`body`、`blocked`（站点返回的状态码、响应体和是否被拦截）；报错信息里的站源名取清单的 `name`。`fetch` 的 `body` 可以是字符串或字节，`binary: true` 时响应的 `body` 为 `Uint8Array`（错误上的 `body` 仍是文本）；`fetch` 的 `direct` 改用不带浏览器指纹的普通连接；`fetchText` 的 `mirrors` 列出主地址失败后依次尝试的候选地址；`preferredSite()` 返回最近一次请求成功的域名（`scheme://host`）。所有请求及 `followRedirects: true` / `fetchText` 的每一跳重定向都须命中白名单（静态或已激活的动态域名），跨站重定向自动剥离敏感头；动态域名直连强制校验目标解析为公网 IP。
  - 动态域名（仅 `api >= 2`）：`setDynamicHosts(hosts)`（覆盖式注册动态公网域名，落盘保存在 `modules/.dynamic-hosts/<id>.json`，`discovered` 模式仅允许注册由 `sources` 响应或重定向发现的域名）、`dynamicHosts()`（返回当前生效的动态域名列表）、`discoveredHosts()`（返回当前候选发现池中的域名列表）。
  - 媒体：`prepareWebMedia(media, sourceName)`、`finishMedia(media)`。`resolveMedia` 返回的 `cencKey`、`hlsKey` 用 Base64 字符串。
  - 目录：`catalogContext()` 返回 `{ more, background }`，`isKnown(id)` 判断剧集是否已在列表里，`reportProgress(items)` 边取边上报。
  - 数据：`loadState(name)`、`saveState(name, value)`（按模块隔离、存到磁盘），`cacheGet(key)`、`cacheSet(key, value, ttlMs)`（同一模块各实例共享的内存缓存，`ttlMs` 为 0 表示不过期，`value` 为 `null` 删除），`exclusive(fn)`，`log(message)`。
  - 解析：`parseUrl(raw)`、`resolveUrl(base, ref)`（按 `base` 解析相对地址）、`parseHtml(text)`（返回 `{ tag, attrs, text, children }` 节点树）、`preserveIntegers(text)`（把 JSON 里超出安全范围的整数改成字符串，再交给 `JSON.parse`）。
  - 字节与加密：`utf8Encode`、`utf8Decode`、`hexEncode`、`hexDecode`、`base64Encode`、`base64Decode`、`md5`、`sha256`、`sha512`、`randomBytes(n)`、`aesCbcEncrypt(key, iv, data)`、`aesCbcDecrypt(key, iv, data)`（都不处理填充）、`aesGcmSeal(key, nonce, plain, aad)`、`aesGcmOpen(key, nonce, sealed, aad)`（校验失败抛错）、`ecdhP256KeyPair()`（返回 `{ privateKey, publicKey }`）、`ecdhP256(privateKey, publicKey)`、`hkdfSha256(secret, salt, info, length)`、`gzip(data)`、`gunzip(data)`（解压后上限 20MB）。字节用 `Uint8Array` 表示，输入也接受字符串（按 UTF-8）和数字数组。站点私有的签名算法写在模块里，JS 的 `BigInt` 足够快。
- 并发：同一个模块会有多个互不共享变量的实例同时执行，跨调用的数据放进状态或缓存；读改写的过程用 `host.exclusive` 包起来，它不可重入，嵌套调用会抛错。
- 调试：在 `native` 下执行 `go run ./cmd/moduletool <模块目录> <请求 JSON>`，在临时数据目录里加载该模块并依次执行请求，例如 `{"action":"catalog","source":"jsexample","page":1}`。
- 运行环境不是浏览器也不是 Node：没有 `fetch`、`URL`、`Buffer`、`atob`、`TextEncoder` 这些全局对象。
- 剧和分集的 ID 会写进用户的追剧、记录和下载，发布后不能改格式。

## 发布

### 本仓库 Android / Windows 开发快照

`lxZhangWeiFeng/myDuanJu` 使用[本仓库打包与 Release 流程](docs/release-process.md)，最近一次成功记录见 [3.0.17+137](docs/releases/3.0.17-137.md)。流程包括版本递增、分组提交、新发布分支推送、`test-build.yml` 构建、签名与产物校验，以及将完整更新说明和安装包发布到 GitHub Releases。该构建工作流不会自动创建 Release，必须完成后续发布和核验。

### 上游全平台发布（仅适用于上游仓库）

以下为 `Xanerix/guoapp` 的上游流程，不是本仓库当前的发布入口。工作流 `.github/workflows/build.yml` 的准备作业限制上游仓库，且仅允许从 `main` 分支发布，推送和 PR 不会自动触发：

- **定时自动构建**：每天 UTC 20:00 自动以 `pre-release` 模式构建滚动测试版并更新 `app-pre-release`（若 `main` 相比上次构建无新提交则跳过）。
- **手动触发**：在 Actions 中运行 **Build app packages**，发布类型默认为正式版（`release`），也可切换为测试版（`pre-release`）。

发布正式版步骤：

1. 同时提升 `pubspec.yaml` 的版本号与构建号。
2. 在 `CHANGELOG.md` 新增同名一节（标题如 `## 1.0.1+101`），工作流会把它写入 Release 说明；未验证的改动标为开发快照。
3. 推送到 `main`，在 Actions 中手动运行 **Build app packages**（保持默认的 `release`）。

正式版工作流先检查版本：tag `app-v{version}`（`+` 替换为 `-`）或同名 Release 已存在时直接失败。随后各平台各构建一份：

| 产物 | 内容 |
| --- | --- |
| `android` | 三种架构 APK，使用发布证书签名并通过指纹校验 |
| `windows` | Windows x64 安装包和便携 ZIP |
| `ios-unsigned` | arm64 iPhone 未签名 IPA |
| `macos` | arm64 + x86_64 通用 dmg，ad-hoc 签名、未公证 |
| `linux` | x86_64 AppImage（Ubuntu 22.04 / glibc 2.35 基线） |

格式、分析、测试不阻塞出包；所有平台全部成功后才创建 tag 和 Release（正式版）或更新滚动 `app-pre-release`（测试版），任一平台失败就不发布，正式版已有 Release 不会被覆盖。

Android 签名只用仓库 Secrets：`SIGNING_KEYSTORE_BASE64`、`SIGNING_KEYSTORE_PASSWORD`、`SIGNING_KEY_ALIAS`、`SIGNING_KEY_PASSWORD`，另需仓库变量 `SIGNING_CERT_SHA256`（证书 SHA-256，冒号和大小写不限），缺任意一项都会失败。CI 通过环境变量把签名传给 Gradle；本机读 `android/key.properties`（不入库）。

包名默认为 `com.todayHappy.app`，可用环境变量 `PACKAGE_NAME` 覆盖（正式发布 CI 取同名仓库变量，私有自测 CI 使用默认包名）。应用显示名为 WYKDJ；安装包前缀和 Windows 可执行文件仍为 `guoapp`。新包名使用独立的应用数据目录，不会自动迁移原版的数据。

Windows 数据目录为 `%APPDATA%\<包名>`：`Runner.rc` 不设 CompanyName，ProductName 为包名，`path_provider` 据此拼出应用支持目录。删除不影响使用的缓存（`covers-v1/`、`catalogs.json`、`rankings.json`）放在 `getApplicationCacheDirectory()` 给出的目录，Windows 为 `%LOCALAPPDATA%\<包名>`，便携版为 `userdata\cache`；初始化时由 `moveLegacyNativeCache` 把数据目录里的旧缓存搬过去，新增缓存文件要写进 `cacheDirectory` 并加到这份清单。站源的 `CatalogState`（红果设备、辅助设备和列表游标）不算缓存，存在数据目录的 `provider-states.json`，旧版写在 `catalogs.json` 里的会在首次启动时迁出。旧版数据在 `%APPDATA%\真果鉴\真果鉴`，`lib/windows_data_migration.dart` 在启动最早阶段检查：新目录为空且旧目录存在时整个改名移入；新目录已有内容或移动失败都不处理，失败写入日志。Android TV 横幅 `tv_banner.png` 只有图标不带文字，改名不用重新生成。

关于页的 GitHub、Telegram 交流群组和更新频道链接分别取环境变量 `PROJECT_URL`、`TELEGRAM_GROUP_URL`、`TELEGRAM_CHANNEL_URL`（CI 取同名仓库变量），由 `scripts/app_build.py` 作为 `--dart-define` 传给 Flutter；没设的链接在关于页不显示，直接 `flutter run` 时需自行加 `--dart-define`。

应用显示名：Android 在 `android/app/build.gradle.kts`，Windows 在 `windows/runner/app_branding.cmake`，iOS 和 macOS 的 `Info.plist` 读取 `APP_DISPLAY_NAME`，macOS 在 `scripts/package_release.py` 打包时还会设置包名并重新签名。各平台图标基于 `scripts/brand_icon.svg`，用 `python scripts/generate_brand_assets.py` 重新生成（需 Pillow 和 resvg-py）。macOS 关闭了 App Sandbox，以便本地播放代理和自选下载目录正常工作；系统代理由 `MainFlutterWindow.swift` 的 `duanju/device` 通道读取。

## 发现页递归分类与集合条目

- 分类节点递归最多三层，第四层截断；站源内 ID 全局唯一，禁止使用应用保留的 `app:` / `local:` 前缀。`selectable: false` 表示纯容器；纯容器没有合法子项时丢弃。旧一级、二级分类协议与 `Provider` 方法签名保持兼容。
- `categories(force)` 可以返回数组，或 `{items, incomplete?, includeAll?}`。默认前置「全部」；平铺列表存在两个以上非空 `group` 且没有嵌套子项时，按首次出现顺序转成容器分组，默认不前置「全部」。显式 `includeAll` 优先。
- 节点可声明 `layout` 与最多八组 `filters`，每组最多六十四个选项。`host.features` 是只读数组：`categoryTree`、`categoryGroup`、`categoryFilters`、`collectionEntry`。
- 没有筛选参数时，JS 仍精确接收 `catalogPage(page, category)` 两个参数；有有效筛选时接收第三个参数 `filters`。筛选键和值在 Go 边界清洗，空值不发送。筛选缓存键使用排序后的 URL 查询编码。
- 条目可携带 `remark`、`kind`、`layout`、`open`、`childCategory`、`childLayout`。`open: "collection"` 进入通用集合目录，`open: "play"` 复用详情页的直接播放流程。目录页支持 `note`、`layout`、`categoryMeta`；`note` 不作为错误，不影响翻页。
- 带筛选参数或不属于静态分类树的目录只进入全局最多六十四项的内存 LRU，沿用十五分钟 TTL；不创建磁盘分类分片、不合并基础剧库。集合入口不合并基础剧库，本地关键词搜索排除集合入口。缓存清理、无痕清理、卸载/重装及站源替换会清理或拒绝旧内存结果。
- 发现页按分组、主分类、二级和三级节点记忆选择，按最终节点记忆筛选；筛选 Feed 最多保留二十四个非活跃实例，淘汰时释放。相邻主分类仅预取无筛选视图。分类表、筛选键与异构布局分段复用已计算结果。
- Phone / Pad 的 PageView 跟随当前分组的主分类；Desktop 延续现有弹层；TV 延续 D-Pad 焦点与侧边选择。顶部分类最多两行，三级和筛选随内容滚动。显式横图、竖图、头像布局覆盖自动比例，未声明布局时沿用 CoverAspectCache。

逻辑自测新增 `native/core/app_catalog_options_test.go` 与 `test/flexible_catalog_test.dart`；使用脱敏假模块验证 api 1/2、分组、无「全部」单分类、三层目录、四层截断、四十四标签、筛选、只读能力、元信息、LRU / TTL / 清理隔离以及旧缓存行为。界面按仓库约定不新增 UI 单测，四端视觉和遥控焦点仍需实机审核。

### 目录协议与分组补充

- JS 的 `catalogPage` 响应同时接受 `categoryMeta` 与 `category` 元信息键；非空的 `categoryMeta` 优先，否则取 `category`，仅在 JS 边界归一。元信息字段为 `id`、`name`、`group`、`layout`、`cover`、`coverUrl`、`remark`；封面按条目相同规则清洗。
- 顶层容器分组中，首组依次保留推荐（源声明支持时）、该源榜单和当前组子分类；其他组只显示其子分类。分组间独立记忆主 Tab。单 Tab 且无子分类时折叠冗余主分类栏，但保留组切换入口。
- 窄屏或 compact 模式中，AppBar 的 title 只放站源。分组与主 Tab 没有子分类时各占一行；有子分类时，组切换胶囊与主 Tab 共用第一行，子分类使用第二行。宽屏且非 compact 时分组可放在标题旁。固定导航最多两行。
- 相邻 PageView 页仅在记忆筛选的 Feed 尚在内存缓存时复用该筛选，否则使用默认视图；页面标识、Feed 查询与滚动位置始终使用同一有效筛选键，不额外预取筛选组合。远端删除筛选组或选项时，失效选择及对应活跃/缓存 Feed 一并释放。
- 分类树尚未加载时，无筛选的分类请求沿用静态缓存路径；带筛选的请求始终只走内存 LRU。分类树已知后，不在树内的目录只走内存 LRU。后续页省略 `layout` 或目录元信息时保留前页值；第一页刷新可清空这些字段。
- 显式横图、竖图、头像布局不监听自动封面比例变化；横竖海报保留排名、已看角标与来源标签。集合头图仅对 `layout: "avatar"`、`kind: "author"` 或 `kind: "actor"` 使用圆形，其余为圆角矩形。
