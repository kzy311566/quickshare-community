# 快享 Quick Share · 服务端部署说明

业务服务端（`quickshare-server`）负责身份、用户名、房间配对码、WebSocket 信令 / 聊天 / 弹幕 /
踢人禁言 / 控制权，以及带宽诊断；媒体面（WebRTC SFU + 内嵌 TURN）由同一进程内的 `server/internal/sfu`
提供。**媒体与业务共用一个进程、一份配置。**

---

## 1. 端口

| 端口 | 协议 | 用途 | 是否必须 |
|---|---|---|---|
| `8080` | TCP | HTTP API + WebSocket（默认） | 必须 |
| `40000` | UDP | WebRTC 媒体单端口复用（所有会话共用） | 必须 |
| `3478` | UDP + TCP | STUN / 内嵌 TURN | 需要 NAT 穿透/中继时 |
| `8443` | TCP | 可选 HTTPS/WSS（`server.tls.enabled=true`） | 可选 |

> 端口均可在配置文件 `server` 段或 `QS_*` 环境变量中修改。
> `mediaUdpPort` 是**单个** UDP 端口（`ice.UDPMux`），不需要开端口段；这一点在云安全组里最容易配错。

## 2. 配置

唯一配置源：`config/quickshare.config.json`（仓库根）。服务端读取其中 `server` / `room` / `quality` 段。

- 指定配置：`--config /etc/quickshare/quickshare.config.json`，或环境变量 `QS_CONFIG=<path>`。
- 默认搜索顺序（相对当前工作目录）：`config/quickshare.config.json`、`../config/...`、
  `../../config/...`、`server/configs/quickshare.config.json`、`configs/...`、`quickshare.config.json`。
- **优先级：环境变量 > 配置文件 > 内置默认值。**

### 环境变量覆盖

| 变量 | 说明 |
|---|---|
| `QS_CONFIG` | 配置文件路径 |
| `QS_HOST` | 客户端连接用的外部域名/IP（用于 `/api/ice`） |
| `QS_PUBLIC_IP` | 1:1 NAT 公网 IP（ICE `NAT1To1IPs`）；留空表示服务器直接可达 |
| `QS_INTERNAL_HOST` | 仅服务端自检使用，不进入客户端 |
| `QS_API_PORT` / `QS_MEDIA_UDP_PORT` / `QS_TURN_PORT` | 端口 |
| `QS_BIND` | 监听地址（默认 `0.0.0.0`） |
| `QS_DATA_DIR` | 数据目录（bbolt 数据库所在） |
| `QS_TOKEN_SECRET` / `QS_TURN_SECRET` | token 签名 / TURN HMAC 密钥；`turnSecret` 为空或仍是 `__TURN_SECRET__` 占位符时不启用 TURN |
| `QS_TLS_ENABLED` / `QS_TLS_PORT` / `QS_TLS_CERT` / `QS_TLS_KEY` | TLS |
| `QS_MAX_MEMBERS` / `QS_CODE_TTL_HOURS` / `QS_CHAT_HISTORY` | 房间人数上限 / 配对码 TTL / 聊天历史条数 |
| `QS_LOG_LEVEL` | 日志级别 |

### 关键字段

```json
{
  "server": {
    "host": "share.example.com",
    "publicIp": "203.0.113.10",
    "apiPort": 8080,
    "mediaUdpPort": 40000,
    "turnPort": 3478,
    "bind": "0.0.0.0",
    "dataDir": "/var/lib/quickshare",
    "tls": { "enabled": false, "port": 8443, "certFile": "", "keyFile": "" },
    "turnSecret": "请替换为随机长字符串"
  },
  "room": { "maxMembers": 50, "codeTtlHours": 24, "chatHistory": 100 },
  "quality": { "layers": [ ... ] }
}
```

- `host`：客户端连接用的外部域名/IP。**构建三端时由 `scripts/gen-config.mjs` 注入产物**，服务端也用于 `/api/ice`。
- `publicIp`：服务端在 1:1 NAT（云主机弹性 IP、家用路由端口映射）之后时填写，ICE 用它发布候选；
  若服务器网卡上就是公网 IP，留空即可。
- `internalHost`：内网自检用（例如 `10.0.0.5`），不会出现在客户端产物里。
- `turnSecret`：非空即启用内嵌 TURN（UDP+TCP 3478），`/api/ice` 会下发 HMAC 临时凭据（有效期 1 小时）。
  公网部署**建议启用**，否则对称 NAT / 企业网下部分用户连不上。

## 3. 快速启动

### 3.1 直接运行（调试）

```bash
cd server
go build -o quickshare-server ./cmd/quickshare-server
QS_DATA_DIR=./data QS_API_PORT=8080 ./quickshare-server --config configs/quickshare.config.json
curl -s http://127.0.0.1:8080/api/health
```

> 媒体层（`server/internal/sfu`）未就绪时可加 `-tags nosfu` 只跑业务/信令链路用于调试：
> `go build -tags nosfu -o quickshare-server ./cmd/quickshare-server`（无真实媒体）。

### 3.2 systemd（推荐）

```bash
sudo ./server/deploy/install.sh --turn-secret "$(openssl rand -hex 16)"
sudo systemctl status quickshare-server
journalctl -u quickshare-server -f
```

安装布局：`/opt/quickshare/quickshare-server`、`/etc/quickshare/quickshare.config.json`、
`/var/lib/quickshare/`（数据库）、`/etc/systemd/system/quickshare-server.service`。

### 3.3 Docker

```bash
cd server/deploy
docker compose up -d --build
docker compose logs -f
```

Dockerfile 为多阶段构建（`golang:1.24` → `debian:bookworm-slim`，静态编译）。
compose 默认 `network_mode: host`（UDP 端口映射最稳）；必须用 bridge 时请改用 `ports:` 段并确认
`40000/udp` 与 `3478/udp` 都做了映射。

## 4. 网络与 NAT

### 4.1 服务器有公网 IP（直连）

- `host` = 公网域名/IP，`publicIp` 留空。
- 防火墙放行 `8080/tcp`、`40000/udp`（以及可选 `3478/udp+tcp`、`8443/tcp`）。

### 4.2 1:1 NAT（云弹性 IP、家用路由映射）

- 网卡上是内网地址，外部通过 NAT 映射到公网 IP。
- 配置 `publicIp` = 公网 IP（或云厂商的 EIP），`host` = 外部域名。ICE 用 `NAT1To1IPs` 发布公网候选。
- 路由器/安全组需把 `40000/udp`、`3478/udp+tcp`、`8080/tcp` 映射到同一台内网主机。

### 4.3 内外网双域名

- `host` 填**外网**域名（客户端产物用它），`internalHost` 填内网地址。
- 内网客户端如果想直连内网地址，需要在内网 DNS 上把同一个外网域名解析到内网 IP（推荐），
  而不是在客户端里切换地址——三端产物里只内联一个 `host`。

### 4.4 防火墙命令

```bash
# ufw
ufw allow 8080/tcp && ufw allow 8443/tcp
ufw allow 3478/udp && ufw allow 3478/tcp
ufw allow 40000/udp

# firewalld
firewall-cmd --permanent --add-port=8080/tcp --add-port=8443/tcp \
  --add-port=3478/udp --add-port=3478/tcp --add-port=40000/udp
firewall-cmd --reload

# nftables
nft add rule inet filter input tcp dport { 8080, 8443, 3478 } accept
nft add rule inet filter input udp dport { 40000, 3478 } accept
```

## 5. TLS

- `server.tls.enabled=true` 时额外监听 `8443`（HTTP 在 8080 继续可用，便于过渡）。
- 配置 `certFile` / `keyFile` 使用正式证书；两者都为空时服务端**自动生成自签名证书**
  （仅建议内网/测试，客户端会报证书不受信）。
- 客户端：`https://host:8443` + `wss://host:8443/ws?token=...`。

## 6. 数据与备份

- bbolt 单文件：`${dataDir}/quickshare.db`（用户、用户名索引、token）。目录需可写。
- 备份：停服后复制该文件，或 `cp` 时确保无写入（bbolt 支持热备份需用 `bbolt backup`）。
- 房间状态是**内存态**，重启后房间全部失效（客户端会收到断线并重连，房主需重新建房）。
- 删除数据文件会清空所有游客身份与用户名占用。

## 7. 日志与排障

- 日志为中文可读文本（`slog`）：启动会打印配置摘要（**不含任何密钥**）、`HTTP 服务已启动 addr=...`、
  `媒体层已启动`。
- 常见问题：

| 现象 | 排查 |
|---|---|
| `/api/health` 不通 | 端口/防火墙；`journalctl -u quickshare-server`；`ss -lntp \| grep 8080` |
| 能连上但画面黑屏 | `40000/udp` 未放行或未映射；`publicIp` 未配置；客户端与服务器不在同一 NAT 视野 |
| 部分用户连不上 | 启用 `turnSecret`，确认 `3478/udp+tcp` 可达；对称 NAT 必须走 TURN |
| WS 频繁断开 | 60s 心跳机制：客户端需每 15s 发 `{"t":"ping"}`；反代需允许 WebSocket 升级（`Upgrade`/`Connection` 头） |
| 用户名冲突 | 大小写不敏感全服唯一，409 `USERNAME_TAKEN` |
| 建房报 `INTERNAL` | 磁盘满 / dataDir 不可写 |
| 端口被占用 | `QS_API_PORT` 等环境变量临时改端口排查 |

- 反向代理（nginx）参考：

```nginx
location / {
    proxy_pass http://127.0.0.1:8080;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_set_header Host $host;
    proxy_read_timeout 120s;
}
```

> WebRTC 媒体**不能**走 HTTP 反代，UDP 端口必须直通服务器。

## 8. 升级

```bash
systemctl stop quickshare-server
sudo ./server/deploy/install.sh --binary ./quickshare-server   # 覆盖二进制
systemctl start quickshare-server
```

数据文件兼容向前升级；回滚旧版本前建议先备份 `quickshare.db`。

## 9. 已知限制

- 房主 WS 断线后房间**立即关闭**（协议 §3.3），房主需重新建房；这是当前协议的既定行为。
- 房间与聊天历史只在内存，重启不保留（仅用户/token/用户名持久化）。
- 服务端不做转码，只做 simulcast 选层；发布端只推 1 层时房客只能选该层。
- `maxMembers` 同时把"已通过 `/api/rooms/join` 但还没建立 WS"的成员计入，避免超卖。
- 自签名 TLS 只适合内网；公网请用正式证书。
