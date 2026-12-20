# 多阶段构建：Go 编译 → 精简运行时镜像
# 构建（在仓库根目录执行）：
#   docker build -f server/deploy/Dockerfile -t quickshare-server:latest .
# 运行：
#   docker run -d --name quickshare-server --network host \
#     -v /var/lib/quickshare:/var/lib/quickshare \
#     -v /etc/quickshare:/etc/quickshare:ro \
#     quickshare-server:latest
# 说明：WebRTC 使用大范围 UDP 端口（默认单端口 40000/udp）与 TURN（3478 udp+tcp），
# 因此推荐 --network host；若用端口映射，必须同时映射 udp（见 docker-compose.yml）。

FROM golang:1.24-bookworm AS builder
WORKDIR /src
ENV CGO_ENABLED=0 GOFLAGS=-mod=mod GOTOOLCHAIN=local
# 先只拷贝依赖清单，利用层缓存
COPY server/go.mod server/go.sum ./server/
WORKDIR /src/server
RUN go mod download
# 再拷贝源码
WORKDIR /src
COPY server/ ./server/
WORKDIR /src/server
# 支持交叉编译：docker build --build-arg TARGETARCH=arm64 ...
ARG TARGETOS=linux
ARG TARGETARCH=arm64
RUN GOOS=${TARGETOS} GOARCH=${TARGETARCH} go build -trimpath -ldflags "-s -w" \
      -o /out/quickshare-server ./cmd/quickshare-server

FROM debian:bookworm-slim
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates tzdata curl \
 && rm -rf /var/lib/apt/lists/*
RUN useradd --system --home-dir /var/lib/quickshare --shell /usr/sbin/nologin quickshare
COPY --from=builder /out/quickshare-server /usr/local/bin/quickshare-server
COPY server/deploy/quickshare.config.container.json /etc/quickshare/quickshare.config.json
RUN mkdir -p /var/lib/quickshare && chown -R quickshare:quickshare /var/lib/quickshare
USER quickshare
WORKDIR /var/lib/quickshare
# apiPort / turnPort / media udp
EXPOSE 8080/tcp 8443/tcp 3478/udp 3478/tcp 40000/udp
ENV QS_CONFIG=/etc/quickshare/quickshare.config.json QS_DATA_DIR=/var/lib/quickshare
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
  CMD curl -fsS http://127.0.0.1:8080/api/health || exit 1
ENTRYPOINT ["/usr/local/bin/quickshare-server"]
CMD ["--config", "/etc/quickshare/quickshare.config.json"]
