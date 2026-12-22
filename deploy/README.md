# deploy —— DDNS 独立部署

- Compose 项目名：`aliyun-ddns`
- 容器名：`aliyun-ddns`
- 镜像：默认 `ghcr.io/chengkni/aliyun-ddns:ddns-2.1.0`（从 GHCR 拉取）；本地构建时用 `chengkni/aliyun-ddns:local`（见下方“本地构建”）

## 文件

```
deploy/
├── docker-compose.yml   # 只有 ddns 一个服务，name: aliyun-ddns
├── .env.example         # 占位值；复制成 .env 后填真实值
├── .gitignore           # 忽略 .env、归档和日志
└── .dockerignore        # 防止将来构建时把 .env 带进上下文
```

## 部署

```bash
cd deploy
cp .env.example .env
chmod 600 .env
vi .env        # 填 ALIYUN_ACCESS_KEY_ID / ALIYUN_ACCESS_KEY_SECRET / DOMAIN / SUBDOMAINS

docker compose pull
docker compose run --rm -e DRY_RUN=1 -e RUN_ONCE=1 ddns   # 只读验证，不写记录
docker compose up -d
docker compose logs -f
```

启动日志应包含：

```
轮询间隔=120s，TTL=600s ...
A 记录拉取完成：N 个 RR
```

## 本地构建（不依赖 GitHub Actions）

拉取最新代码后在仓库根目录执行本地构建脚本，先跑单元测试，再用本机 Docker 构建镜像：

```bash
git pull
./scripts/build.sh --yes                  # 默认构建 chengkni/aliyun-ddns:local
./scripts/build.sh --dry-run              # 只看构建计划
./scripts/build.sh --tag chengkni/aliyun-ddns:local --yes
```

在 `deploy/.env` 中用 `ALIYUN_DDNS_IMAGE=chengkni/aliyun-ddns:local` 指定本地镜像，然后重建容器：

```bash
cd deploy
docker compose up -d --force-recreate
```

回滚到发布镜像：删除 `.env` 里的 `ALIYUN_DDNS_IMAGE` 或改回 GHCR 标签，再 `docker compose pull && docker compose up -d --force-recreate`。
脚本拒绝覆盖 `ghcr.io/chengkni/aliyun-ddns` 的发布标签，避免和 CI 产物混淆。

## 轮询与 TTL

- `INTERVAL_SECONDS=120`：每 2 分钟检查一次公网 IP，最多 2 分钟发现变化；
- `RECORD_TTL=600`：DNS 缓存最多 10 分钟；
- 端到端最坏约 12 分钟（2 分钟发现 + 10 分钟缓存）；
- 每轮只调用一次 `DescribeDomainRecords` 拉全量记录，只对变化的记录发更新请求。

`INTERVAL_SECONDS` 最低 60。降得更低前，确认阿里云 API 配额和 IP 回显服务的频率限制。

## 版本标签与更新

`deploy/docker-compose.yml` 使用 `ddns-<package.json 版本>`（当前 `ddns-2.1.0`）。
同一版本内的重新构建会移动这个可变标签，所以每次部署执行：

```bash
git pull
cd deploy
docker compose pull      # 拉取当前版本的最新构建
docker compose up -d
```

Action 只在 `package.json` 版本变化时（例如 `2.1.0` → `2.1.1`）更新 compose 的标签并提交；
同版本构建不需要改 compose，靠 `docker compose pull` 获取最新镜像。

## 镜像与回滚

| 标签 | 含义 |
|---|---|
| `ddns-<版本>` | 该版本的最新构建（可变，compose 使用） |
| `build-<run>` | 某次构建（不可变，精确回滚） |
| `latest` | 默认分支最新构建（可变） |
| `fp-<指纹>` | 按构建输入定位 |
| `sha-<提交>` | 按提交定位（回滚首选） |

回滚时把 `image:` 固定到 `sha-<提交>`，然后：

```bash
docker compose pull
docker compose up -d --force-recreate
```

## 安全

- 容器以 `nobody`（65534）运行，根文件系统只读，`cap_drop: ALL`，不监听端口；
- `.env` 权限 600，已被 `.gitignore` / `.dockerignore` 排除；
- `network_mode: host` 只用于 IPv6 探测，不暴露任何监听端口。

> 不要再运行第二个名为 `aliyun-ddns` 的容器（`container_name` 冲突）。切换部署位置前，先停掉旧的同名容器。

## 日志保留

`docker-compose.yml` 的 json-file 轮转参数支持从 `.env` 配置：

```dotenv
LOG_MAX_SIZE=20m   # 单个日志文件上限
LOG_MAX_FILE=7     # 保留文件数上限
```

- 默认 `20m × 7`，总上限约 140MB；按当前约 1.7MB/天，可回溯约 80 天。
- 留空时使用 compose 里的默认值；修改后执行 `docker compose up -d` 重建容器生效（不会改变解析记录）。
