#!/usr/bin/env bash
# 快享 Quick Share 服务端安装脚本（Linux + systemd）
#
# 用法：
#   sudo ./install.sh                       # 从源码构建并安装
#   sudo ./install.sh --binary ./quickshare-server
#   sudo ./install.sh --turn-secret 'xxx'   # 同时启用内嵌 TURN
#   sudo ./install.sh --api-port 8080 --media-udp-port 40000 --turn-port 3478
#
# 安装布局：
#   /opt/quickshare/quickshare-server        可执行文件
#   /etc/quickshare/quickshare.config.json   配置
#   /var/lib/quickshare/                     bbolt 数据库（用户/token）
#   /etc/systemd/system/quickshare-server.service
set -euo pipefail

PREFIX=/opt/quickshare
CONF_DIR=/etc/quickshare
DATA_DIR=/var/lib/quickshare
SERVICE=/etc/systemd/system/quickshare-server.service
SERVICE_USER=quickshare
BINARY=""
TURN_SECRET=""
API_PORT=""
MEDIA_UDP_PORT=""
TURN_PORT=""

log()  { printf '\033[32m[install]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[warn]\033[0m %s\n' "$*"; }
die()  { printf '\033[31m[error]\033[0m %s\n' "$*" >&2; exit 1; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --binary)         BINARY="${2:-}"; shift 2 ;;
    --turn-secret)    TURN_SECRET="${2:-}"; shift 2 ;;
    --api-port)       API_PORT="${2:-}"; shift 2 ;;
    --media-udp-port) MEDIA_UDP_PORT="${2:-}"; shift 2 ;;
    --turn-port)      TURN_PORT="${2:-}"; shift 2 ;;
    -h|--help)        sed -n '2,20p' "$0"; exit 0 ;;
    *) die "未知参数: $1" ;;
  esac
done

[[ "$(id -u)" -eq 0 ]] || die "请用 root 运行（sudo ./install.sh）"
command -v systemctl >/dev/null || die "未检测到 systemd"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_SERVER_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"   # server/
REPO_ROOT="$(cd "$REPO_SERVER_DIR/.." && pwd)"    # 仓库根

# 1) 二进制
if [[ -z "$BINARY" ]]; then
  command -v go >/dev/null || die "未安装 Go；请用 --binary 指定已编译的可执行文件"
  log "从源码构建（$REPO_SERVER_DIR）"
  ( cd "$REPO_SERVER_DIR" && CGO_ENABLED=0 go build -trimpath -ldflags "-s -w" -o /tmp/quickshare-server ./cmd/quickshare-server )
  BINARY=/tmp/quickshare-server
fi
[[ -x "$BINARY" ]] || die "二进制不可执行: $BINARY"

# 2) 用户与目录
if ! id -u "$SERVICE_USER" >/dev/null 2>&1; then
  log "创建系统用户 $SERVICE_USER"
  useradd --system --home-dir "$DATA_DIR" --shell /usr/sbin/nologin "$SERVICE_USER"
fi
install -d -o "$SERVICE_USER" -g "$SERVICE_USER" -m 0750 "$DATA_DIR" "$PREFIX"
install -d -m 0755 "$CONF_DIR"

log "安装二进制到 $PREFIX/quickshare-server"
install -m 0755 "$BINARY" "$PREFIX/quickshare-server"

# 3) 配置（已存在则不覆盖）
if [[ -f "$CONF_DIR/quickshare.config.json" ]]; then
  warn "配置文件已存在，保持不动: $CONF_DIR/quickshare.config.json"
else
  SRC=""
  for c in "$REPO_SERVER_DIR/configs/quickshare.config.json" "$SCRIPT_DIR/quickshare.config.container.json"; do
    [[ -f "$c" ]] && SRC="$c" && break
  done
  [[ -n "$SRC" ]] || die "找不到默认配置文件"
  log "安装配置到 $CONF_DIR（来自 $SRC）"
  install -m 0600 "$SRC" "$CONF_DIR/quickshare.config.json"
  python3 - "$CONF_DIR/quickshare.config.json" "$DATA_DIR" "${API_PORT:-8080}" \
      "${MEDIA_UDP_PORT:-40000}" "${TURN_PORT:-3478}" "$TURN_SECRET" <<'PY'
import json, secrets, sys
path, data_dir, api_port, media_port, turn_port, turn_secret = sys.argv[1:7]
with open(path) as f:
    cfg = json.load(f)
s = cfg.setdefault("server", {})
s["dataDir"] = data_dir
s["apiPort"] = int(api_port)
s["mediaUdpPort"] = int(media_port)
s["turnPort"] = int(turn_port)
s["bind"] = s.get("bind") or "0.0.0.0"

def bad(v):
    return (not v) or v.startswith("__") or len(v) < 32

if bad(s.get("tokenSecret")):
    s["tokenSecret"] = secrets.token_hex(32)
    print("[install] 已生成随机 tokenSecret（32 字节）")
if turn_secret:
    s["turnSecret"] = turn_secret
elif bad(s.get("turnSecret")):
    s["turnSecret"] = secrets.token_hex(32)
    print("[install] 已生成随机 turnSecret（32 字节），内嵌 TURN 已启用；如不需要可置空")

if bad(s.get("host")):
    print("[install] 警告：server.host 仍是占位符，请改成客户端连接的外部域名/IP 后重启服务")
with open(path, "w") as f:
    json.dump(cfg, f, ensure_ascii=False, indent=2)
    f.write("\n")
PY
fi

# 4) systemd
log "安装 systemd unit"
install -m 0644 "$SCRIPT_DIR/quickshare-server.service" "$SERVICE"
systemctl daemon-reload
systemctl enable --now quickshare-server
sleep 1
systemctl --no-pager --lines=10 status quickshare-server || true

PORT="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["server"]["apiPort"])' "$CONF_DIR/quickshare.config.json")"
log "健康检查: http://127.0.0.1:${PORT}/api/health"
if curl -fsS --max-time 5 "http://127.0.0.1:${PORT}/api/health" >/dev/null 2>&1; then
  log "服务已就绪 ✅"
else
  warn "健康检查未通过，请查看: journalctl -u quickshare-server -n 50 --no-pager"
fi

cat <<EOF

防火墙放行（按需选择其一）：
  ufw:      ufw allow 8080/tcp; ufw allow 8443/tcp; ufw allow 3478; ufw allow 40000/udp
  firewalld: firewall-cmd --permanent --add-port=8080/tcp --add-port=8443/tcp \\
               --add-port=3478/udp --add-port=3478/tcp --add-port=40000/udp && firewall-cmd --reload
  nftables: 见 server/deploy/README.md

若服务器位于 1:1 NAT 之后，请在配置里设置 server.publicIp（公网 IP）与 server.host（外部域名）。
EOF
