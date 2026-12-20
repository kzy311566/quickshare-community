# 快享 Quick Share

自托管屏幕共享与房间聊天。Flutter 客户端支持 Windows、Android 手机及 Android TV，Go 服务端负责 HTTP、WebSocket 信令和 WebRTC 媒体转发。当前为测试版。

## 本地启动

使用 Go 1.24.6 或更高版本，在 Bash 中运行：

```sh
cd server
export QS_TOKEN_SECRET="$(openssl rand -hex 32)"
go run ./cmd/quickshare-server --config configs/quickshare.config.json
```

生产环境请持久化独立随机密钥，使用 HTTPS/WSS，限制服务器配置文件权限。不要提交部署配置、签名密钥或会话数据。跨网络部署需配置 `QS_HOST`、`QS_MEDIA_HOST`、`QS_PUBLIC_IP` 和相应的外部端口映射。HTTP 和 UDP 可以使用不同域名。仅有信令连接不能保证媒体可达。

## Windows 客户端

安装 Flutter 和 Visual Studio C++ 桌面开发工具，在 Git Bash 从仓库根目录执行：

```sh
bash scripts/flutter-prepare.sh
cd clients/flutter
flutter pub get
flutter test
flutter build windows --release
```

也可以从 Actions 的 Windows 任务获取压缩包，解压整个目录再运行。首次启动输入自己的服务器地址，例如本机测试可用 `http://127.0.0.1:8080`。选择发起共享并确认显示器，另一台设备连接同一服务器后输入六位配对码。只向信任的用户授予远程控制权限。

Android 在生成脚手架后用 `flutter build apk --release --flavor phone` 或 `flutter build apk --release --flavor tv --dart-define=QS_IS_TV=true` 构建。发布时请使用自己的正式签名。尚未完成 Android 真机验证。

## 许可

本项目原创代码使用 GNU General Public License version 3 only（SPDX: GPL-3.0-only），详见 [LICENSE](LICENSE)。第三方依赖遵循各自许可证。本软件不提供任何担保。
