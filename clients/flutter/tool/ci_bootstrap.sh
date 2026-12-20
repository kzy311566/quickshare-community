#!/usr/bin/env bash
# 快享 Flutter 客户端 · CI/本地引导脚本
#
# 作用：在没有 android/ windows/ 脚手架的干净仓库里，生成 Flutter 平台工程，
#       然后把本目录（clients/flutter）的 pubspec/lib/platform 覆盖回去，
#       保证 flutter create 不会冲掉我们的依赖与源码。
#
# 用法：bash clients/flutter/tool/ci_bootstrap.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if ! command -v flutter >/dev/null 2>&1; then
  echo "flutter 未安装：请先安装 Flutter 3.27+（Dart 3.6+）" >&2
  exit 1
fi

BACKUP="$(mktemp -d)"
trap 'rm -rf "$BACKUP"' EXIT

cp pubspec.yaml analysis_options.yaml "$BACKUP"/
cp -r lib "$BACKUP"/lib
cp -r platform "$BACKUP"/platform

echo "==> flutter create（生成 android/windows 脚手架）"
flutter create --platforms=android,windows --org com.quickshare --project-name quickshare_app .

echo "==> 恢复本目录的 pubspec/lib"
cp "$BACKUP"/pubspec.yaml "$BACKUP"/analysis_options.yaml ./
rm -rf lib
cp -r "$BACKUP"/lib ./lib

echo "==> 覆盖平台文件"
mkdir -p android windows
cp -r "$BACKUP"/platform/android/. android/
cp -r "$BACKUP"/platform/windows/. windows/

echo "==> flutter pub get"
flutter pub get

echo "==> 完成。构建示例："
cat <<'TIP'
flutter build apk --release --flavor phone --split-per-abi \
  --dart-define=QS_HOST=share.example.com --dart-define=QS_API_PORT=8080
flutter build apk --release --flavor tv --split-per-abi \
  --dart-define=QS_IS_TV=true --dart-define=QS_HOST=share.example.com --dart-define=QS_API_PORT=8080
flutter build windows --release --dart-define=QS_HOST=share.example.com --dart-define=QS_API_PORT=8080
TIP
