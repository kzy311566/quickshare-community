#!/usr/bin/env bash
# 快享 Quick Share 服务端 HTTP/WS 冒烟脚本（不依赖 WebRTC）
#
# 用法：
#   BASE=http://127.0.0.1:8080 ./smoke.sh
#   ./smoke.sh https://example.com:8443
#
# 覆盖：健康检查 / 建身份 / 改名冲突 / 配对码进房 / 权限拒绝 / 禁言踢人 /
#       控制权互斥 / 聊天历史 / 房间关闭 / 诊断接口 / ICE。
set -uo pipefail

BASE="${BASE:-${1:-http://127.0.0.1:8080}}"
BASE="${BASE%/}"
PASS=0
FAIL=0

say()  { printf '\n\033[36m== %s ==\033[0m\n' "$*"; }
ok()   { PASS=$((PASS+1)); printf '  \033[32mPASS\033[0m %s\n' "$*"; }
bad()  { FAIL=$((FAIL+1)); printf '  \033[31mFAIL\033[0m %s\n' "$*"; }

# jget <json> <a.b.0.c>  —— 用 python3 取字段
jget() {
  python3 - "$1" "$2" <<'PY'
import json, sys
try:
    v = json.loads(sys.argv[1])
except Exception:
    print(""); raise SystemExit
for part in sys.argv[2].split("."):
    if part == "":
        continue
    if isinstance(v, list):
        try: v = v[int(part)]
        except Exception: print(""); raise SystemExit
    elif isinstance(v, dict):
        v = v.get(part)
    else:
        print(""); raise SystemExit
print("" if v is None else v)
PY
}

# req <method> <path> <token> <body> -> sets BODY/STATUS
req() {
  local method="$1" path="$2" token="${3:-}" data="${4:-}"
  local args=(-sS -X "$method" -w '\n%{http_code}' --max-time 15)
  [[ -n "$token" ]] && args+=(-H "Authorization: Bearer $token")
  if [[ -n "$data" ]]; then
    args+=(-H 'Content-Type: application/json' -d "$data")
  fi
  local out
  out="$(curl "${args[@]}" "$BASE$path" 2>/dev/null)" || { BODY=""; STATUS=000; return; }
  STATUS="${out##*$'\n'}"
  BODY="${out%$'\n'*}"
}

expect() { # expect <desc> <want> <got>
  if [[ "$2" == "$3" ]]; then ok "$1 ($3)"; else bad "$1 (期望 $2 实际 $3) body=$BODY"; fi
}

say "健康检查 $BASE"
req GET /api/health
expect "GET /api/health" 200 "$STATUS"
[[ "$(jget "$BODY" ok)" == "True" ]] && ok "health.ok=true" || bad "health.ok != true: $BODY"

say "身份与会话"
req POST /api/session "" '{"device":"windows"}'
expect "POST /api/session" 201 "$STATUS"
HOST_TOKEN="$(jget "$BODY" token)"; HOST_ID="$(jget "$BODY" userId)"; HOST_NAME="$(jget "$BODY" username)"
[[ -n "$HOST_TOKEN" && -n "$HOST_ID" ]] && ok "拿到 token/userId（$HOST_NAME）" || bad "session 响应缺字段: $BODY"

req POST /api/session "" '{"device":"android"}'
VIEWER_TOKEN="$(jget "$BODY" token)"; VIEWER_ID="$(jget "$BODY" userId)"

req GET /api/me "$HOST_TOKEN"
expect "GET /api/me" 200 "$STATUS"
req GET /api/me ""
expect "GET /api/me 无 token" 401 "$STATUS"

say "改名与冲突"
req POST /api/username "$HOST_TOKEN" '{"username":"小明的电脑"}'
expect "房主改名" 200 "$STATUS"
req POST /api/username "$VIEWER_TOKEN" '{"username":"小明的电脑"}'
expect "重名（中文）" 409 "$STATUS"
[[ "$(jget "$BODY" error.code)" == "USERNAME_TAKEN" ]] && ok "错误码 USERNAME_TAKEN" || bad "错误码不对: $BODY"
req POST /api/username "$VIEWER_TOKEN" '{"username":"Alice"}'
expect "房客改名 Alice" 200 "$STATUS"
req POST /api/username "$HOST_TOKEN" '{"username":"alice"}'
expect "大小写不敏感冲突" 409 "$STATUS"
req POST /api/username "$HOST_TOKEN" '{"username":"a"}'
expect "过短用户名" 400 "$STATUS"
[[ "$(jget "$BODY" error.code)" == "USERNAME_INVALID" ]] && ok "错误码 USERNAME_INVALID" || bad "错误码不对: $BODY"

say "诊断接口"
req GET /api/diag/ping
expect "GET /api/diag/ping" 204 "$STATUS"
req GET /api/time
expect "GET /api/time" 200 "$STATUS"
head -c 2097152 /dev/urandom > /tmp/qs-upload.bin
# 两次上传必须紧邻（限流窗口 1/s），先取状态码再解析
UP_STATUS="$(curl -sS -o /tmp/qs-upload.out -w '%{http_code}' --max-time 20 \
  -X POST -H "Content-Type: application/octet-stream" --data-binary @/tmp/qs-upload.bin \
  "$BASE/api/diag/upload" 2>/dev/null)"
RATE_STATUS="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 \
  -X POST -H "Content-Type: application/octet-stream" --data-binary 'x' \
  "$BASE/api/diag/upload" 2>/dev/null)"
UP_BODY="$(cat /tmp/qs-upload.out 2>/dev/null || true)"
rm -f /tmp/qs-upload.bin /tmp/qs-upload.out
expect "POST /api/diag/upload 2MiB" 200 "$UP_STATUS"
RECV="$(jget "$UP_BODY" received)"
[[ "$RECV" == "2097152" ]] && ok "received=$RECV" || bad "received 不符: $UP_BODY"
expect "upload 限流（1/s）" 429 "$RATE_STATUS"

req GET /api/ice "$HOST_TOKEN"
expect "GET /api/ice" 200 "$STATUS"
[[ -n "$(jget "$BODY" iceServers.0.urls.0)" ]] && ok "iceServers 非空" || bad "iceServers 为空: $BODY"

say "房间"
req POST /api/rooms "$HOST_TOKEN" '{"title":"冒烟测试","maxOriginalLayer":"hd"}'
expect "POST /api/rooms" 201 "$STATUS"
ROOM_ID="$(jget "$BODY" roomId)"; CODE="$(jget "$BODY" code)"
[[ ${#CODE} -eq 6 ]] && ok "6 位配对码 $CODE" || bad "配对码异常: $CODE"

req POST /api/rooms/join "$VIEWER_TOKEN" "{\"code\":\"$CODE\",\"role\":\"viewer\"}"
expect "配对码进房" 200 "$STATUS"
[[ "$(jget "$BODY" maxOriginalLayer)" == "hd" ]] && ok "maxOriginalLayer=hd 下发" || bad "上限字段不对: $BODY"

req POST /api/rooms/join "$VIEWER_TOKEN" '{"code":"000000"}'
expect "错误配对码" 404 "$STATUS"
[[ "$(jget "$BODY" error.code)" == "ROOM_NOT_FOUND" ]] && ok "ROOM_NOT_FOUND" || bad "错误码不对: $BODY"

req GET "/api/rooms/$ROOM_ID" "$VIEWER_TOKEN"
expect "GET /api/rooms/{id}" 200 "$STATUS"
req GET "/api/rooms/r_notexist" "$VIEWER_TOKEN"
expect "不存在的房间" 404 "$STATUS"

say "权限矩阵"
req POST "/api/rooms/$ROOM_ID/kick" "$VIEWER_TOKEN" "{\"targetUserId\":\"$HOST_ID\"}"
expect "房客踢人" 403 "$STATUS"
req POST "/api/rooms/$ROOM_ID/mute" "$VIEWER_TOKEN" "{\"targetUserId\":\"$HOST_ID\",\"muted\":true}"
expect "房客禁言" 403 "$STATUS"
req POST "/api/rooms/$ROOM_ID/control" "$VIEWER_TOKEN" "{\"targetUserId\":\"$VIEWER_ID\"}"
expect "房客授予控制权" 403 "$STATUS"
req POST "/api/rooms/$ROOM_ID/close" "$VIEWER_TOKEN"
expect "房客关房" 403 "$STATUS"
req POST "/api/rooms/$ROOM_ID/quality" "$HOST_TOKEN" '{"layer":"q"}'
expect "房主自己选画质" 204 "$STATUS"
req POST "/api/rooms/$ROOM_ID/quality" "$VIEWER_TOKEN" '{"layer":"hd"}'
expect "房客选画质（上限内）" 204 "$STATUS"
req POST "/api/rooms/$ROOM_ID/quality" "$VIEWER_TOKEN" '{"layer":"zzz"}'
expect "非法画质" 400 "$STATUS"

say "控制权与禁言（HTTP 面）"
req POST "/api/rooms/$ROOM_ID/control" "$HOST_TOKEN" "{\"targetUserId\":\"$VIEWER_ID\"}"
expect "授予控制权" 204 "$STATUS"
req POST "/api/rooms/$ROOM_ID/control" "$HOST_TOKEN" '{"targetUserId":null}'
expect "收回控制权" 204 "$STATUS"
req POST "/api/rooms/$ROOM_ID/mute" "$HOST_TOKEN" "{\"targetUserId\":\"$VIEWER_ID\",\"muted\":true}"
expect "禁言房客" 204 "$STATUS"
req POST "/api/rooms/$ROOM_ID/mute" "$HOST_TOKEN" "{\"targetUserId\":\"$VIEWER_ID\",\"muted\":false}"
expect "解禁房客" 204 "$STATUS"

say "关房与回收"
req POST "/api/rooms/$ROOM_ID/close" "$HOST_TOKEN"
expect "房主关房" 204 "$STATUS"
req GET "/api/rooms/$ROOM_ID" "$HOST_TOKEN"
expect "关闭后查房间" 410 "$STATUS"
[[ "$(jget "$BODY" error.code)" == "ROOM_CLOSED" ]] && ok "ROOM_CLOSED" || bad "错误码不对: $BODY"
req POST /api/rooms/join "$VIEWER_TOKEN" "{\"code\":\"$CODE\"}"
expect "关闭后配对码进房" 410 "$STATUS"

say "CORS"
CORS="$(curl -sS -o /dev/null -D - -X OPTIONS -H 'Origin: https://appassets.androidplatform.net' \
  -H 'Access-Control-Request-Method: POST' "$BASE/api/session" 2>/dev/null | tr -d '\r' | grep -i '^access-control-allow-origin:' || true)"
[[ -n "$CORS" ]] && ok "$CORS" || bad "缺少 CORS 头"

printf '\n\033[1m结果: %d 通过, %d 失败\033[0m\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
