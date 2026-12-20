#!/usr/bin/env bash
# flutter-prepare.sh — 为 Flutter 工程生成平台脚手架并覆盖自定义平台文件
#
# 本仓库只提交 lib/ 与 platform/ 覆盖文件；android/、windows/ 由 `flutter create` 生成，
# 再把 platform/<platform>/ 下的文件覆盖进去（保持标准 Flutter 工程结构）。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/clients/flutter"

[[ -f "$APP/pubspec.yaml" ]] || { echo "缺少 clients/flutter/pubspec.yaml"; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "[flutter-prepare] flutter create scaffold"
( cd "$APP" && flutter create --platforms=android,windows --org com.quickshare --project-name quickshare_app "$TMP/scaffold" >/dev/null )

cp -r "$TMP/scaffold/android" "$APP/android"
cp -r "$TMP/scaffold/windows" "$APP/windows"

# 覆盖自定义平台文件（只覆盖存在的文件）
if [[ -d "$APP/platform/android" ]]; then
  echo "[flutter-prepare] overlay platform/android"
  cp -r "$APP/platform/android/." "$APP/android/"
fi
if [[ -d "$APP/platform/windows" ]]; then
  echo "[flutter-prepare] overlay platform/windows"
  cp -r "$APP/platform/windows/." "$APP/windows/"
fi

# 如果提供了自己的 MainActivity 包路径，删掉脚手架生成的那个
if [[ -f "$APP/android/app/src/main/kotlin/com/quickshare/app/MainActivity.kt" ]]; then
  rm -rf "$APP/android/app/src/main/kotlin/com/quickshare/quickshare_app"
fi

echo "[flutter-prepare] done"
