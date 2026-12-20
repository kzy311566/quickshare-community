# Windows 平台文件（Flutter）

本目录不包含完整 Windows runner —— `flutter create --platforms=windows` 会生成标准 runner
（`windows/runner/...`、`CMakeLists.txt`、`quickshare_app.exe` 目标），CI 生成后用本目录覆盖：

```bash
cp -r clients/flutter/platform/windows/. windows/
```

包含内容：

| 文件 | 说明 |
|---|---|
| `assets/injector.ps1` | 常驻 PowerShell 输入注入 helper（来自 `apps/desktop/injector/injector.ps1`），由 `pubspec.yaml` 的 `assets:` 打包，运行时释放到临时目录再启动 |
| `installer.nsi` | NSIS 安装包脚本：`makensis /DAPP_VERSION=1.0.0 /DSRC_DIR=build/windows/x64/runner/Release /DOUT_DIR=build/windows platform/windows/installer.nsi` |

> 若需要自定义窗口标题/图标/单实例，请在 CI 覆盖后修改 `windows/runner/main.cpp` 与 `Runner.rc`。
