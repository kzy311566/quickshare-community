# 快享 Quick Share · Flutter 客户端（Android 手机 / Android TV / Windows）

> **1.0.0**（`version: 1.0.0+10000`）。服务端与协议不变：HTTP/WS 契约见 `docs/PROTOCOL.md`，
> 共享 SDK 语义见 `docs/SHARED-API.md`。三端由同一份 Flutter 代码构建，Android 两个 flavor
> （`phone` = `com.quickshare.app`、`tv` = `com.quickshare.tv`）与 Windows 桌面。

## 目录结构

```
clients/flutter/
├── pubspec.yaml                 # 依赖与版本（1.0.0+10000）
├── analysis_options.yaml        # flutter_lints + 工程规范
├── lib/
│   ├── main.dart                # 入口：TV 横屏沉浸式、Provider、ToastHost
│   ├── core/
│   │   ├── config.dart          # --dart-define 配置（QS_HOST/QS_API_PORT/QS_IS_TV/QS_TLS）
│   │   ├── models.dart          # 协议模型（Session/Room/Member/Chat/Signal/ControlEvent…）
│   │   ├── api_client.dart      # HTTP：session/rename/room/join/kick/mute/control/quality/ice/ping/upload
│   │   ├── ws_client.dart       # WS：信封、15s 心跳、指数退避重连、join/chat/mic/quality/control/signal/host.screen
│   │   ├── quality.dart         # 画质决策（70% 预算、q/hd/sd、只发布选中档及以下、自定义上限）
│   │   ├── webrtc_service.dart  # flutter_webrtc：pub(屏幕+system+mic, simulcast rid)/sub(收流渲染)
│   │   ├── discovery.dart       # UDP 41234 广播：probe/announce/pair/pair.ok（手机搜 TV、手机当 TV 麦）
│   │   ├── control.dart         # 控制事件发送（节流/seq）+ Windows PowerShell 注入器
│   │   ├── audio_meter.dart     # getStats() 音频电平（100ms，取不到给 0）
│   │   └── platform_bridge.dart # MethodChannel → Android 保活前台服务/电池优化设置
│   ├── state/app_state.dart     # ChangeNotifier：会话/房间/成员/聊天/画质/麦克风/发现/toast
│   └── ui/
│       ├── theme.dart           # Piik 浅色 token（wall/paper/ink/primary、圆角 24、软阴影）
│       ├── screens/             # launch / username / host_wizard / host_room / join / viewer_room / tv_home
│       └── widgets/             # SquircleCard+PillButton+StatusChip / Dock / MicMeter / DanmakuLayer /
│                                # VideoView / QualityPicker / MemberSheet / ChatPanel / Toast
└── platform/
    ├── android/                 # 覆盖 flutter create 生成的文件（Manifest/build.gradle.kts/MainActivity/SessionService/strings/banner）
    └── windows/
        ├── assets/injector.ps1  # 输入注入 helper（从 apps/desktop/injector 复制，打包进 assets）
        └── installer.nsi        # NSIS 安装包脚本（CI: makensis）
```

## 环境要求

- Flutter **3.27+**（Dart 3.6+，与 `environment.sdk: >=3.6.0 <4.0.0` 一致）
- Android：SDK 35、build-tools 35.0.0、JDK 17
- Windows：Visual Studio 2022 C++ 工作负载（`flutter build windows`）

## 构建

配置通过 `--dart-define` 在**构建期**注入（运行时不存在可读配置文件，UI/日志不显示地址）：

```bash
# Android 手机（通用包，双 ABI 由 split-per-abi 产出）
flutter build apk --release --flavor phone --split-per-abi \
  --dart-define=QS_HOST=share.example.com \
  --dart-define=QS_API_PORT=8080

# Android TV（横屏 10-foot，无房主入口）
flutter build apk --release --flavor tv --split-per-abi \
  --dart-define=QS_IS_TV=true \
  --dart-define=QS_HOST=share.example.com \
  --dart-define=QS_API_PORT=8080

# Windows
flutter build windows --release \
  --dart-define=QS_HOST=share.example.com \
  --dart-define=QS_API_PORT=8080

# Windows 安装包（可选）
makensis /DAPP_VERSION=1.0.0 \
  /DSRC_DIR=build/windows/x64/runner/Release \
  /DOUT_DIR=build/windows \
  platform/windows/installer.nsi
```

- TLS：加 `--dart-define=QS_TLS=true` → `https/wss`。
- `QS_API_PORT` 用**对外端口**（NAT 外侧，配置里的 `publicApiPort`）。
- 产物：`build/app/outputs/flutter-apk/app-phone-{arm64-v8a,armeabi-v7a}-release.apk`、
  `app-tv-*.apk`、`build/windows/x64/runner/Release/quickshare_app.exe`。

### CI 集成方式

推荐直接跑引导脚本（会先备份 `pubspec.yaml`/`lib`，再 `flutter create`，最后覆盖回来，
避免 `flutter create` 冲掉依赖与源码）：

```bash
bash clients/flutter/tool/ci_bootstrap.sh
flutter build apk --release --flavor phone --split-per-abi --dart-define=...
```

手工等价步骤：

```bash
flutter create --platforms=android,windows --org com.quickshare --project-name quickshare_app .
# 重要：flutter create 可能重写 pubspec/lib，覆盖后必须恢复本目录版本
cp clients/flutter/pubspec.yaml clients/flutter/analysis_options.yaml .
rm -rf lib && cp -r clients/flutter/lib lib
cp -r clients/flutter/platform/android/. android/
cp -r clients/flutter/platform/windows/. windows/
flutter pub get
```

> `android/app/build.gradle.kts` 已声明 `phone`/`tv` flavor、`compileSdk 35`、`minSdk 24`、
> `targetSdk 35`、applicationId 与 debug 签名；`MainActivity` 包名为
> `com.quickshare.quickshare_app`（`namespace` 与之对应）。

## 架构要点

| 层 | 职责 |
|---|---|
| `core/` | 纯协议/网络/媒体封装，不依赖 UI；可单测 |
| `state/app_state.dart` | 唯一可变状态（ChangeNotifier）；UI 只读 + 调方法 |
| `ui/` | 纯展示（screens/widgets/theme）；不直接碰 HTTP/WS/WebRTC |

媒体模型（PROTOCOL §5）：与服务器之间最多两条 PeerConnection —
`pub`（客户端 offer，房主推 屏幕+系统声音+麦克风；房客只推 mic）与 `sub`（服务端 offer，客户端 answer 收流）。
视频默认按 `q/hd/sd` 配 simulcast，**只发布选中档及以下**；轨道 stream id = 发布者 `userId`。

## 操作

### 手机

- 启动页：`我是房主`（屏幕/系统声音/麦克风）/ `我是房客`（配对码或附近电视）。
- 房主向导：连接检测 → 屏幕/带宽结果 → 采集设置 → 自定义画质（高度/帧率/码率上限）→ 6 位配对码。
- 房间页：预览 + 悬浮 Dock（成员/聊天/画质/麦克风/设置/结束）+ 弹幕；成员抽屉里可踢人/禁言/授权控制。
- 房客页：远端画面 + Dock（画质/声音/麦克风/成员/聊天/控制）+ 被授权后出现触控板浮层。
- 附近电视：`join` 页自动搜索同一 Wi-Fi 的 TV，点卡片发配对 → TV 确认 → 手机以「电视麦克风」进房开麦。

### Android TV

- 遥控器：方向键切焦点、OK/Enter 选中、Back/Esc 返回；无房主入口（TV 只能当房客）。
- 首页：`输入配对码` / `手机当麦克风`（附近手机列表）；收到配对请求弹原生风格确认框。
- 电视自带麦克风优先；需要时在房间页切「手机麦克风」（手机端配对后开麦）。

### Windows

- 与手机同一套 UI；房主可共享桌面（`getDisplayMedia`）与系统声音（Windows 端由 flutter_webrtc 采集）。
- 作为**被控端**时：`WindowsInjector` 用打包的 `injector.ps1` 常驻 PowerShell，按行收 JSON 注入
  `move/button/wheel/key/text`（坐标归一化 → 主屏物理像素）。
- 需要允许 PowerShell 执行；首次运行会在临时目录释放脚本。

## 已知限制

1. **系统声音**：Android 依赖 MediaProjection 音频捕获（10+、部分 ROM/应用不支持）；失败自动降级为仅麦克风，
   不会中断共享。Windows 走系统 loopback，能力取决于 flutter_webrtc。
2. **音量**：flutter_webrtc 没有跨平台「扬声器音量」API，目前提供**静音开关**（远端音轨 `enabled`）
   与系统音量提示；精细音量条留待插件升级。
3. **真机未验证**：本仓库容器（aarch64）无 Flutter SDK/真机，代码只做静态审查；媒体链路需 CI 构建后真机联调。
4. **TV 输入**：TV 不提供大号数字键盘，只给输入框（遥控器数字键/系统软键盘）+ 加入。
5. **Windows 注入**：需要系统允许 PowerShell；无反作弊/管理员权限提权能力（普通用户权限注入）。
6. **保活**：Android 前台服务（`SessionService`，类型 `microphone|mediaPlayback`）+ WakeLock/WifiLock，
   但国产 ROM 的省电策略仍可能强杀，需要用户把应用设为「无限制电量/允许后台运行」。
7. **simulcast**：三档编码由 flutter_webrtc 的 `sendEncodings` 下发；若设备/插件只接受单层，
   会自动退化为单层（服务端按实际发布的 `host.state.layers` 裁剪）。
8. **轨道 label**：flutter_webrtc 不提供设置 `MediaStreamTrack.label` 的 API，音频轨以
   「显示流音频（系统声音）在前、麦克风在后」的顺序发布；服务端如需严格按 `label=system/mic`
   区分，请按 track kind + 发布顺序归一（客户端已按此顺序推送，见 `webrtc_service.dart`）。

## 验证状态（本容器无 Flutter SDK，已做的静态验证）

本容器（aarch64）没有 Flutter SDK，且官方 SDK（1.52GB）在容器网络下只有 ~0.16–0.6 MB/s，
全量下载不可行。因此用 **Dart 3.14 SDK + 真实 webrtc_interface 1.6.0 源码 + 少量签名桩** 做了类型检查：

| 范围 | 方式 | 结果 |
|---|---|---|
| `core/`（config/models/quality/api/ws/audio_meter/discovery/webrtc_service/control/platform_bridge，~2500 行） | `dart analyze`，类型来自**真实** webrtc_interface；http/ws/shared_preferences/flutter/services 为签名桩 | ✅ No issues |
| `state/app_state.dart`（~700 行） | 同上（`dart:ui` 隔离在 `core/screen_probe.dart`，桩替换） | ✅ No issues |
| WebRTC/WS/包 API 签名 | 直接下载 `flutter_webrtc-1.7.0` / `webrtc_interface-1.6.0` / `dart_webrtc-1.9.0` / `web_socket_channel-3.0.3` 源码逐项核对（`getDisplayMedia`、`addTransceiver`、`RTCRtpEncoding`、`getStats`→`List<StatsReport>`、`RTCVideoView`、`WebSocketChannel.ready` 等） | ✅ 一致 |
| Material 图标名 | 用 Flutter 3.50.1 `icons.dart` 校验全部 39 个 `Icons.*` | ✅ 全部存在 |
| 括号/相对 import/`state.*` 成员引用 | 脚本静态检查（Dart+Kotlin，32 文件） | ✅ 无问题 |
| 画质/模型单测 | `test/quality_test.dart`、`test/models_test.dart`（CI `flutter test`）；本机用等价纯 Dart 自检跑了同一批断言 | ✅ 全部通过（2K240+100M→原画；只发布选中档及以下；上限裁剪；JSON 宽松解析） |
| UI widget 层（screens/widgets/theme/main） | **未做类型检查**（需要真实 Flutter SDK） | ⏳ 依赖 CI 首次 `flutter analyze` |
| Android/Windows 平台构建 | 未做（需要 Flutter SDK + Android/VS 工具链） | ⏳ 依赖 CI |

CI 首次跑建议先 `flutter analyze` + `flutter test`，再构建；若报 Flutter/Kotlin 版本相关错误，优先看
「已知限制」与 `platform/android/app/build.gradle.kts` 的 `kotlinOptions`（Kotlin 2.2+ 可换成
`kotlin { compilerOptions { jvmTarget = JvmTarget.JVM_17 } }`）。

## 版本

`1.0.0+10000`（pubspec / Android `versionCode=10000, versionName=1.0.0`）。
