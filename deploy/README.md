# deploy —— DDNS 独立部署

- Compose 项目名：`aliyun-ddns`
- 容器名：`aliyun-ddns`
- 镜像：`ghcr.io/chengkni/aliyun-ddns:ddns-2.1.0`（从 GHCR 拉取，不本地构建）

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

## 轮询与 TTL

- `INTERVAL_SECONDS=120`：每 2 分钟检查一次公网 IP，最多 2 分钟发现变化；
- `RECORD_TTL=600`：DNS 缓存最多 10 分钟；
- 端到端最坏约 12 分钟（2 分钟发现 + 10 分钟缓存）；
- 每轮只调用一次 `DescribeDomainRecords` 拉全量记录，只对变化的记录发更新请求。

`INTERVAL_SECONDS` 最低 60。降得更低前，确认阿里云 API 配额和 IP 回显服务的频率限制。

## 自动更新镜像标签

每次构建成功后，Action 会把 `deploy/docker-compose.yml` 的 `image:` 更新为本次构建的
不可变标签 `build-<run>` 并提交回仓库。因此：

```bash
git pull
cd deploy
docker compose up -d
```

就能拿到这次构建的镜像；`build-<run>` 与本次 Git commit、构建指纹一一对应。

## 镜像与回滚

| 标签 | 含义 |
|---|---|
| `build-<run>` | 本次构建，Action 自动写入 compose（不可变） |
| `ddns-2.1.0` | 2.1.0 的最新构建（可变） |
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
