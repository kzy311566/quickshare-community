#!/usr/bin/env bash
# run.sh — 快享 Quick Share 服务端一键运行 / 安装为 systemd 服务
#
# 用法（在本目录或任意位置执行均可）：
#   sudo bash run.sh --host share.example.com --public-ip 192.0.2.10 \
#        --api-port 8080 --public-api-port 18081 \
#        --media-udp-port 40001 --public-turn-port 3478
#
#   sudo bash run.sh ... --systemd        # 安装为 systemd 服务（开机自启 + 崩溃重启）
#   bash run.sh ... --foreground          # 前台运行（调试，Ctrl+C 停止）
#   bash run.sh ... --check               # 只做预检（端口/配置/防火墙），不启动
#   bash run.sh --stop                    # 停止 systemd 服务
#   bash run.sh --status                  # 查看状态 + 健康检查
#   bash run.sh --uninstall               # 卸载 systemd 服务（保留数据）
#
# 参数：
#   --host HOST                客户端连接的外部域名/IP（必填）
#   --public-ip IP             1:1 NAT 公网 IP（服务器直连公网可空）
#   --api-port N               服务端 HTTP/WS 监听端口（默认 8080）
#   --public-api-port N        客户端看到的 HTTP/WS 端口（NAT 映射，默认同 --api-port）
#   --media-udp-port N         服务端媒体 UDP 监听端口（默认 40000）
#   --public-media-udp-port N  客户端看到的媒体端口（**必须等于监听端口**，默认相同）
#   --turn-port N              TURN 监听端口（默认 3478）
#   --public-turn-port N       客户端看到的 TURN 端口（默认同 --turn-port）
#   --turn-secret S            TURN 密钥（不填自动生成，内嵌 TURN 即启用）
#   --data-dir DIR             数据目录（默认 /var/lib/quickshare）
#   --use-config               使用 --config 指定的“已填好”的配置文件（不再重新生成；适合部署包里带配置的场景）
#   --binary PATH              使用指定二进制（默认自动构建或使用本目录下的 quickshare-server）
#   --config PATH              使用指定配置文件模板（默认仓库 config/quickshare.config.json）
#   --firewall / --no-firewall 是否自动配置 ufw/firewalld（默认自动）
#   --no-build                 跳过自动构建
#
# 说明：服务端媒体端口（UDP）在 WebRTC 里直接作为 ICE 候选端口，NAT 必须
#       **同号映射**（外部 40001 → 内部 40001）。HTTP 端口可以不同号
#       （外部 18081 → 内部 8080），客户端构建时会用 --public-api-port。
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# 工具链环境（本地构建时用）
[[ -x /usr/local/go/bin/go ]] && export PATH="/usr/local/go/bin:$PATH"
export TMPDIR="${TMPDIR:-/root/tmp}"
export GOCACHE="${GOCACHE:-/root/.cache/go-build}"
export GOMODCACHE="${GOMODCACHE:-/root/go/pkg/mod}"
export GOTOOLCHAIN="${GOTOOLCHAIN:-local}"
export CGO_ENABLED="${CGO_ENABLED:-0}"
mkdir -p "$TMPDIR" 2>/dev/null || true

HOST=""; MEDIA_HOST=""; PUBLIC_IP=""; API_PORT=8080; PUBLIC_API_PORT=0; API_PORT_SET=0
MEDIA_PORT=40000; PUBLIC_MEDIA_PORT=0
TURN_PORT=3478; PUBLIC_TURN_PORT=0
TURN_SECRET=""; DATA_DIR="/var/lib/quickshare"
BINARY=""; TEMPLATE="$REPO_ROOT/config/quickshare.config.json"
MODE="systemd"; FIREWALL="auto"; BUILD=1; USE_CONFIG=0
PREFIX="/opt/quickshare"; CONF_DIR="/etc/quickshare"
CONF="$CONF_DIR/quickshare.config.json"
SERVICE="/etc/systemd/system/quickshare-server.service"
SERVICE_USER="quickshare"

log()  { printf '\033[32m[run]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[run][warn]\033[0m %s\n' "$*"; }
die()  { printf '\033[31m[run][error]\033[0m %s\n' "$*" >&2; exit 1; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --host) HOST="${2:-}"; shift 2 ;;
    --media-host) MEDIA_HOST="${2:-}"; shift 2 ;;
    --public-ip) PUBLIC_IP="${2:-}"; shift 2 ;;
    --api-port) API_PORT="${2:-}"; API_PORT_SET=1; shift 2 ;;
    --public-api-port) PUBLIC_API_PORT="${2:-}"; shift 2 ;;
    --media-udp-port) MEDIA_PORT="${2:-}"; shift 2 ;;
    --public-media-udp-port) PUBLIC_MEDIA_PORT="${2:-}"; shift 2 ;;
    --turn-port) TURN_PORT="${2:-}"; shift 2 ;;
    --public-turn-port) PUBLIC_TURN_PORT="${2:-}"; shift 2 ;;
    --turn-secret) TURN_SECRET="${2:-}"; shift 2 ;;
    --data-dir) DATA_DIR="${2:-}"; shift 2 ;;
    --binary) BINARY="${2:-}"; shift 2 ;;
    --config) TEMPLATE="${2:-}"; shift 2 ;;
    --firewall) FIREWALL="yes"; shift ;;
    --no-firewall) FIREWALL="no"; shift ;;
    --no-build) BUILD=0; shift ;;
    --use-config) USE_CONFIG=1; shift ;;
    --foreground) MODE="foreground"; shift ;;
    --systemd) MODE="systemd"; shift ;;
    --check) MODE="check"; shift ;;
    --stop) MODE="stop"; shift ;;
    --status) MODE="status"; shift ;;
    --uninstall) MODE="uninstall"; shift ;;
    -h|--help) sed -n '2,42p' "$0"; exit 0 ;;
    *) die "未知参数: $1（--help 查看用法）" ;;
  esac
done

is_port_num() { [[ "${1:-}" =~ ^[0-9]+$ ]] && (( $1 >= 1 && $1 <= 65535 )); }

port_free_tcp() {
  # 返回 0=空闲，1=被占用
  python3 - "$1" <<'PY' 2>/dev/null
import socket, sys
p=int(sys.argv[1])
s=socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
try:
    s.bind(("0.0.0.0", p))
except OSError:
    sys.exit(1)
finally:
    s.close()
PY
}

port_free_udp() {
  python3 - "$1" <<'PY' 2>/dev/null
import socket, sys
p=int(sys.argv[1])
s=socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
try:
    s.bind(("0.0.0.0", p))
except OSError:
    sys.exit(1)
finally:
    s.close()
PY
}

health_check() {
  local port="${PUBLIC_API_PORT:-$API_PORT}"
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    if curl -fsS -m 2 "http://127.0.0.1:${API_PORT}/api/health" >/tmp/qs-health.json 2>/dev/null; then
      log "健康检查通过：$(cat /tmp/qs-health.json)"
      return 0
    fi
    sleep 0.5
  done
  warn "健康检查未通过（服务可能未启动或端口被占用）"
  return 1
}

show_firewall_hint() {
  local api="$1" pubapi="$2" media="$3" turn="$4"
  local relay_lo=$((turn + 1)) relay_hi=$((turn + 100))
  cat <<EOF
  需要放行的端口：
    TCP ${pubapi}  （NAT → 内部 ${api}；若同号则只需 ${api}）
    UDP ${media}  （必须内外同号，NAT → 内部 ${media}）
    TCP+UDP ${turn} （TURN；未映射可忽略）
    UDP ${relay_lo}-${relay_hi} （TURN relay 端口范围）
EOF
}

apply_firewall() {
  local api="$1" media="$2" turn="$3"
  local relay_lo=$((turn + 1)) relay_hi=$((turn + 100))
  if [[ "$FIREWALL" == "no" ]]; then show_firewall_hint "$api" "${PUBLIC_API_PORT:-$api}" "$media" "$turn"; return; fi
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    log "配置 ufw 规则"
    ufw allow "${PUBLIC_API_PORT:-$api}/tcp" >/dev/null 2>&1 || true
    ufw allow "$api/tcp" >/dev/null 2>&1 || true
    ufw allow "$media/udp" >/dev/null 2>&1 || true
    ufw allow "$turn/tcp" >/dev/null 2>&1 || true
    ufw allow "$turn/udp" >/dev/null 2>&1 || true
    ufw allow "$relay_lo:$relay_hi/udp" >/dev/null 2>&1 || true
    ufw reload >/dev/null 2>&1 || true
  elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state 2>/dev/null | grep -q running; then
    log "配置 firewalld 规则"
    firewall-cmd --permanent --add-port="${PUBLIC_API_PORT:-$api}/tcp" >/dev/null 2>&1 || true
    firewall-cmd --permanent --add-port="$api/tcp" >/dev/null 2>&1 || true
    firewall-cmd --permanent --add-port="$media/udp" >/dev/null 2>&1 || true
    firewall-cmd --permanent --add-port="$turn/tcp" >/dev/null 2>&1 || true
    firewall-cmd --permanent --add-port="$turn/udp" >/dev/null 2>&1 || true
    firewall-cmd --permanent --add-port="$relay_lo-$relay_hi/udp" >/dev/null 2>&1 || true
    firewall-cmd --reload >/dev/null 2>&1 || true
  else
    warn "未检测到 active 的 ufw/firewalld，请手动放行："
    show_firewall_hint "$api" "${PUBLIC_API_PORT:-$api}" "$media" "$turn"
  fi
}

# ------------------------------------------------------------------ 管理命令
if [[ "$MODE" == "stop" ]]; then
  systemctl stop quickshare-server 2>/dev/null || true
  log "已停止 systemd 服务（若存在）"
  exit 0
fi
if [[ "$MODE" == "status" ]]; then
  systemctl --no-pager status quickshare-server 2>/dev/null || warn "systemd 服务未安装"
  health_check || true
  exit 0
fi
if [[ "$MODE" == "uninstall" ]]; then
  systemctl disable --now quickshare-server 2>/dev/null || true
  rm -f "$SERVICE"
  systemctl daemon-reload 2>/dev/null || true
  log "已卸载 systemd 服务；二进制/配置/数据保留在 $PREFIX、$CONF_DIR、$DATA_DIR"
  exit 0
fi

[[ -f "$TEMPLATE" ]] || die "找不到配置文件：$TEMPLATE"

if [[ "$USE_CONFIG" -eq 1 ]]; then
  # 直接使用已填好的配置：读出端口/地址，不再重新生成
  eval "$(python3 - "$TEMPLATE" <<'PY'
import json, shlex, sys
c = json.load(open(sys.argv[1]))["server"]
def pub(v, fallback):
    v = int(v or 0)
    return v if v > 0 else int(fallback)
print("HOST=%s" % shlex.quote(str(c.get("host", ""))))
print("PUBLIC_IP=%s" % shlex.quote(str(c.get("publicIp", ""))))
print("API_PORT=%d" % int(c.get("apiPort", 8080)))
print("PUBLIC_API_PORT=%d" % pub(c.get("publicApiPort"), c.get("apiPort", 8080)))
print("MEDIA_PORT=%d" % int(c.get("mediaUdpPort", 40000)))
print("PUBLIC_MEDIA_PORT=%d" % pub(c.get("publicMediaUdpPort"), c.get("mediaUdpPort", 40000)))
print("TURN_PORT=%d" % int(c.get("turnPort", 3478)))
print("PUBLIC_TURN_PORT=%d" % pub(c.get("publicTurnPort"), c.get("turnPort", 3478)))
PY
)"
  [[ -n "$HOST" ]] || die "配置里的 server.host 为空：请先填好客户端连接地址"
  [[ "$HOST" != *"__"* ]] || die "配置里的 server.host 仍是占位符，请改成真实地址"
  log "使用已有配置：host=${HOST} api=${API_PORT}→${PUBLIC_API_PORT} media=${MEDIA_PORT} turn=${TURN_PORT}→${PUBLIC_TURN_PORT}"
else
  [[ -n "$HOST" ]] || die "缺少 --host（客户端连接的外部域名/IP），或使用 --use-config 指定已填好的配置。示例：--host share.example.com --public-ip 192.0.2.10"
  [[ "$HOST" != *"://"* ]] || die "--host 不要带协议前缀"
  [[ "$HOST" != *":"* ]] || die "--host 不要带端口"

  (( PUBLIC_API_PORT > 0 )) || PUBLIC_API_PORT="$API_PORT"
  (( PUBLIC_MEDIA_PORT > 0 )) || PUBLIC_MEDIA_PORT="$MEDIA_PORT"
  (( PUBLIC_TURN_PORT > 0 )) || PUBLIC_TURN_PORT="$TURN_PORT"
  for p in "$API_PORT" "$PUBLIC_API_PORT" "$MEDIA_PORT" "$PUBLIC_MEDIA_PORT" "$TURN_PORT" "$PUBLIC_TURN_PORT"; do
    is_port_num "$p" || die "端口不合法：$p"
  done
  [[ "$PUBLIC_MEDIA_PORT" == "$MEDIA_PORT" ]] || warn "媒体 UDP 端口内外不同号（${MEDIA_PORT}→${PUBLIC_MEDIA_PORT}）：服务端会改写 SDP 候选端口，要求 NAT 保持源端口（实测 x2 网关可用）"
fi

# --------------------------------------------------------------- 预检：端口
log "预检端口占用 …"
# 8080 常被其它 Web 服务占用：仅在“重新生成配置”模式下自动改用 18080
if [[ "$USE_CONFIG" -eq 0 && "$API_PORT_SET" -eq 0 ]] && ! port_free_tcp "$API_PORT"; then
  warn "TCP $API_PORT 已被其它服务占用，自动改用内部端口 18080（外部映射仍指向 ${PUBLIC_API_PORT}）"
  API_PORT=18080
  (( PUBLIC_API_PORT == 8080 )) && PUBLIC_API_PORT=18080
fi
port_free_udp "$MEDIA_PORT" || die "UDP $MEDIA_PORT 已被占用，请换 --media-udp-port 或先停止占用进程（ss -lunp | grep $MEDIA_PORT）"
if ! port_free_tcp "$API_PORT"; then
  warn "TCP $API_PORT 已被占用！"
  echo "  常见原因：服务器上已有其它 Web 服务（返回 {\"status\":\"ok\",\"uptime\":...} 那种就不是本服务）。"
  echo "  解决办法：改用其它内部端口，例如 --api-port 18080（外部映射仍指向 18081 即可），"
  echo "            然后重建客户端（内部端口变化不影响外部地址）。"
  die "内部 HTTP 端口 $API_PORT 不可用"
fi
port_free_tcp "$TURN_PORT" >/dev/null 2>&1 || warn "TCP $TURN_PORT 已被占用（TURN 可能启动失败，可换 --turn-port）"
port_free_udp "$TURN_PORT" >/dev/null 2>&1 || warn "UDP $TURN_PORT 已被占用（TURN 可能启动失败）"

# ----------------------------------------------------------- 生成/写入配置
if [[ "$USE_CONFIG" -eq 1 ]]; then
  TMP_CONF="$TEMPLATE"
  log "使用已有配置文件：$TMP_CONF"
else
TMP_CONF="$(mktemp /tmp/quickshare-conf.XXXXXX.json)"
cp "$TEMPLATE" "$TMP_CONF"
export QS_MEDIA_HOST="${MEDIA_HOST:-$HOST}"
python3 - "$TMP_CONF" "$HOST" "$PUBLIC_IP" "$API_PORT" "$PUBLIC_API_PORT" \
  "$MEDIA_PORT" "$PUBLIC_MEDIA_PORT" "$TURN_PORT" "$PUBLIC_TURN_PORT" \
  "$TURN_SECRET" "$DATA_DIR" <<'PY'
import json, secrets, sys
(path, host, public_ip, api, pub_api, media, pub_media, turn, pub_turn,
 turn_secret, data_dir) = sys.argv[1:12]
with open(path) as f:
    cfg = json.load(f)
s = cfg.setdefault("server", {})
s.update({
    "host": host,
    "mediaHost": host if not os.environ.get("QS_MEDIA_HOST") else os.environ["QS_MEDIA_HOST"],
    "publicIp": public_ip or "",
    "apiPort": int(api),
    "publicApiPort": int(pub_api) if int(pub_api) != int(api) else 0,
    "mediaUdpPort": int(media),
    "publicMediaUdpPort": int(pub_media) if int(pub_media) != int(media) else 0,
    "turnPort": int(turn),
    "publicTurnPort": int(pub_turn) if int(pub_turn) != int(turn) else 0,
    "bind": s.get("bind") or "0.0.0.0",
    "dataDir": data_dir,
})
def weak(v): return (not v) or str(v).startswith("__") or len(str(v)) < 32
if weak(s.get("tokenSecret")):
    s["tokenSecret"] = secrets.token_hex(32)
if turn_secret:
    s["turnSecret"] = turn_secret
elif weak(s.get("turnSecret")):
    s["turnSecret"] = secrets.token_hex(32)
with open(path, "w") as f:
    json.dump(cfg, f, ensure_ascii=False, indent=2)
    f.write("\n")
print("[run] 配置已生成：host=%s publicIp=%s api=%s→%s media=%s→%s turn=%s→%s" % (
    host, public_ip or "(空)", api, pub_api, media, pub_media, turn, pub_turn))
PY
[[ $? -eq 0 ]] || die "写配置失败"
fi

# --------------------------------------------------------------- 获取二进制
if [[ -z "$BINARY" ]]; then
  if [[ "$BUILD" -eq 1 ]] && command -v go >/dev/null 2>&1 && [[ -f "$REPO_ROOT/server/go.mod" ]]; then
    log "构建服务端二进制（Go）…"
    ( cd "$REPO_ROOT/server" && go build -trimpath -ldflags "-s -w" -o /tmp/quickshare-server ./cmd/quickshare-server ) || die "Go 构建失败"
    BINARY=/tmp/quickshare-server
  elif [[ -x "$SCRIPT_DIR/quickshare-server" ]]; then
    BINARY="$SCRIPT_DIR/quickshare-server"
  elif [[ -x "$PREFIX/quickshare-server" ]]; then
    BINARY="$PREFIX/quickshare-server"
  else
    die "找不到可执行服务端；请用 --binary 指定，或安装 Go 后重试"
  fi
fi
[[ -x "$BINARY" || -f "$BINARY" ]] || die "二进制不可执行：$BINARY"

# ----------------------------------------------------------- 配置合法性预检
log "校验配置（本地启动一次做 dry check）…"
"$BINARY" --config "$TMP_CONF" --check 2>/dev/null && log "配置校验通过" || warn "二进制不支持 --check 或配置有警告，继续"

if [[ "$MODE" == "check" ]]; then
  log "预检完成，未启动服务。"
  show_firewall_hint "$API_PORT" "$PUBLIC_API_PORT" "$MEDIA_PORT" "$TURN_PORT"
  rm -f "$TMP_CONF"
  exit 0
fi

# ------------------------------------------------------------- 前台运行模式
if [[ "$MODE" == "foreground" ]]; then
  log "前台运行（Ctrl+C 停止）。日志同时写入 /tmp/quickshare-server.log"
  "$BINARY" --config "$TMP_CONF" 2>&1 | tee /tmp/quickshare-server.log
  exit $?
fi

# --------------------------------------------------------------- systemd 安装
[[ "$(id -u)" -eq 0 ]] || die "安装 systemd 需要 root：sudo bash run.sh ..."
command -v systemctl >/dev/null 2>&1 || die "系统没有 systemd；请用 --foreground 运行"

log "安装到 $PREFIX / $CONF_DIR"
install -d -m 0755 "$PREFIX" "$CONF_DIR"
install -m 0755 "$BINARY" "$PREFIX/quickshare-server"
install -m 0600 "$TMP_CONF" "$CONF"
rm -f "$TMP_CONF"
install -d -m 0755 "$DATA_DIR"
id "$SERVICE_USER" >/dev/null 2>&1 || useradd --system --home-dir "$DATA_DIR" --shell /usr/sbin/nologin "$SERVICE_USER"
chown -R "$SERVICE_USER:$SERVICE_USER" "$DATA_DIR"
chown "$SERVICE_USER:$SERVICE_USER" "$CONF" 2>/dev/null || true

log "写入 systemd unit"
cat > "$SERVICE" <<EOF
[Unit]
Description=Quick Share 快享 屏幕共享服务端
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=$SERVICE_USER
Group=$SERVICE_USER
WorkingDirectory=$PREFIX
ExecStart=$PREFIX/quickshare-server --config $CONF
LimitNOFILE=65536
KillSignal=SIGTERM
TimeoutStopSec=15
Restart=on-failure
RestartSec=3
NoNewPrivileges=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable quickshare-server >/dev/null 2>&1 || true
systemctl restart quickshare-server || die "systemd 启动失败：journalctl -u quickshare-server -n 50 --no-pager"
sleep 1
systemctl --no-pager --lines=15 status quickshare-server || true

if health_check; then
  log "服务已就绪 ✅"
else
  warn "服务未通过健康检查，日志："
  journalctl -u quickshare-server -n 50 --no-pager 2>/dev/null || true
fi

apply_firewall "$API_PORT" "$MEDIA_PORT" "$TURN_PORT"

cat <<EOF

==================== 快享服务端已启动 ====================
  客户端连接地址：${HOST}:${PUBLIC_API_PORT}          （构建客户端时用 host=${HOST} apiPort=${PUBLIC_API_PORT}）
  媒体 UDP（内外同号）：${MEDIA_PORT}
  TURN：${TURN_PORT}（对外 ${PUBLIC_TURN_PORT}），relay UDP $((TURN_PORT+1))-$((TURN_PORT+100))
  配置文件：${CONF}（0600，含 tokenSecret/turnSecret，勿外泄）
  管理命令：
    systemctl status quickshare-server
    journalctl -u quickshare-server -f
    bash $0 --status | --stop | --uninstall
  自检：curl -fsS http://127.0.0.1:${API_PORT}/api/health
=========================================================
EOF
