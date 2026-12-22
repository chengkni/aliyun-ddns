# aliyun-ddns

用阿里云 DNS OpenAPI 维护一组 **A / AAAA** 记录的 DDNS。镜像由 GitHub Actions 构建并推送到 GHCR，使用方只负责 `pull`。

- 官方 `@alicloud/alidns20150109` v2 SDK
- IPv4 始终维护，IPv6 可选（`ENABLE_IPV6`，默认关闭）
- 只更新 `SUBDOMAINS` 里列出的 RR
- 每轮只拉一次全量记录，按 RR 比对；只对变化的记录发更新请求
- 拒绝把私网、回环、链路本地、ULA、CGNAT 地址写入 DNS
- `DRY_RUN=1` 只查询不写入；`RUN_ONCE=1` 跑一轮退出
- 容器非 root、只读文件系统、`cap_drop: ALL`，不监听任何端口

## 镜像

```
ghcr.io/chengkni/aliyun-ddns:ddns-2.1.0   # 版本标签（可变）
ghcr.io/chengkni/aliyun-ddns:latest       # 默认分支最新
ghcr.io/chengkni/aliyun-ddns:build-<run>  # 本次构建（deploy compose 自动指向）
ghcr.io/chengkni/aliyun-ddns:fp-<指纹>    # 不可变，按构建输入定位
ghcr.io/chengkni/aliyun-ddns:sha-<提交>   # 对应提交
```

公开镜像，`docker pull` 不需要登录 GitHub。

> `deploy/docker-compose.yml` 使用 `ddns-<package.json 版本>`（当前 `ddns-2.1.0`）。
> 同一版本内的重新构建会移动这个可变标签；部署时 `git pull` 后在 `deploy/`
> 执行 `docker compose pull && docker compose up -d`。Action 只在版本号变化时
> 更新 compose 的标签。

> `latest` **不会自动更新**，仍然要显式 `docker compose pull`。想要每次启动都拉最新，再加 `pull_policy: always`——代价是某次重启后行为可能和之前不同。
> 需要完全可复现时用 `fp-<指纹>` 或 `sha-<提交>`。
>
> `ddns-<版本>` 是**可变标签**：同一版本重新构建会覆盖它。每次构建会创建一个不可变 Release，标签为 `ddns-<版本>-fp-<指纹>`，离线归档挂在该 Release 下；旧的 `ddns-<版本>` Release 仅在首次构建时创建，不再原地覆盖。

## 运行

本仓库只产出镜像；部署用的 compose、`.env` 和站点配置在外部的部署目录中。

最小示例：

```bash
docker run -d --name aliyun-ddns \
  --restart unless-stopped \
  --network host \
  --read-only \
  --user 65534:65534 \
  --cap-drop ALL \
  --security-opt no-new-privileges \
  -e TZ=Asia/Shanghai \
  -e ALIYUN_ACCESS_KEY_ID=<...> \
  -e ALIYUN_ACCESS_KEY_SECRET=<...> \
  -e DOMAIN=example.com \
  -e SUBDOMAINS=llm,home,api \
  ghcr.io/chengkni/aliyun-ddns:ddns-2.1.0
```

首次部署建议先用只读模式验证 AK 权限：

```bash
docker run --rm --network host \
  -e ALIYUN_ACCESS_KEY_ID=<...> \
  -e ALIYUN_ACCESS_KEY_SECRET=<...> \
  -e DOMAIN=example.com \
  -e SUBDOMAINS=llm \
  -e DRY_RUN=1 -e RUN_ONCE=1 \
  ghcr.io/chengkni/aliyun-ddns:ddns-2.1.0
```

## 环境变量

| 变量 | 必填 | 默认 | 说明 |
|---|---|---|---|
| `TZ` | 否 | `Asia/Shanghai` | 日志时区 |
| `ALIYUN_ACCESS_KEY_ID` | 是 | — | RAM 子账号 AccessKeyId |
| `ALIYUN_ACCESS_KEY_SECRET` | 是 | — | RAM 子账号 AccessKeySecret |
| `DOMAIN` | 是 | — | 主域名 |
| `SUBDOMAINS` | 是 | — | 逗号分隔的 RR 列表 |
| `RECORD_TTL` | 否 | `600` | A / AAAA 的 TTL（秒） |
| `INTERVAL_SECONDS` | 否 | `120` | 轮询间隔（秒），最低 60 |
| `IP_URLS` | 否 | oray / ip.3322.net / myip.ipip.net | IPv4 探测源，按顺序回退；必须使用国内直连源，避免经代理出口时拿到 VPS IP |
| `ENABLE_IPV6` | 否 | `0` | 是否同时维护 AAAA |
| `IPV6_URLS` | 否 | 6.ipw.cn / ipv6.icanhazip.com / ipv6.ident.me | IPv6 探测源 |
| `DRY_RUN` | 否 | `0` | `1` = 只查询不写入 |
| `RUN_ONCE` | 否 | `0` | `1` = 跑一轮退出 |

## IPv6

开启前确认：本机有公网 IPv6（不是 `fe80::` / `fd00::`），防火墙已放行服务端口，然后设 `ENABLE_IPV6=1`。

容器因此使用 `network_mode: host`——Docker 默认 bridge 没有 IPv6，容器访问不了 IPv6-only 的探测地址。容器不监听端口，host 网络只用于出站。

## 构建策略

镜像由 `.github/workflows/build.yml` 构建：

- **测试**：`npm ci` + `node --test` + 语法检查，PR 也会跑。
- **构建指纹**：`应用版本 + package-lock 哈希 + 源码哈希 + Dockerfile 哈希 + node:22-alpine 的 digest`。定时任务只在指纹变化时构建。
- **多架构**：`linux/amd64` + `linux/arm64`（buildx + QEMU）。
- **依赖更新**：Dependabot 每周提 npm / GitHub Actions 的 PR；minor / patch 在 CI 通过后自动合并，major 留人工。基础镜像走浮动 tag，由每日指纹探测跟随补丁。
- **离线归档**：每次构建把两个架构的镜像 `docker save` 后附到 `ddns-<版本>-fp-<指纹>` 的 GitHub Release，国内拉 GHCR 慢时可直接下载 `docker load`。每个指纹一个 Release，依赖或基础镜像变化会自然产生新 Release。

> **自动合并的前提**：仓库 Settings → General 打开 **Allow auto-merge**；给 `master` 配分支保护，要求 `测试` 检查通过、且必须走 PR。没有分支保护时 `gh pr merge --auto` 可能在测试完成前就合并。

### 本地构建

拉取最新代码后不依赖 GitHub Actions，直接用本机 Docker 构建镜像（先跑本地测试）：

```bash
git pull
./scripts/build.sh --yes              # 构建 chengkni/aliyun-ddns:local
./scripts/build.sh --dry-run          # 只打印构建计划
```

在 `deploy/.env` 中设置 `ALIYUN_DDNS_IMAGE=chengkni/aliyun-ddns:local` 后，用 `docker compose up -d --force-recreate` 使用本地镜像；删除该变量即可切回 GHCR 发布镜像。脚本不会覆盖 `ghcr.io/chengkni/aliyun-ddns` 的发布标签。

## 安全

- 仓库和镜像中不含任何凭据；`.env` 被 `.gitignore` / `.dockerignore` 双重排除。
- CI 只用 `GITHUB_TOKEN`（`packages: write` / Release 用 `contents: write`），不需要 PAT。
- 建议使用只授予 `AliyunDNSFullAccess` 的 RAM 子账号，并定期轮换。
