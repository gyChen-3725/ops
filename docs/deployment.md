# 部署手册

面向操作者：一台新服务器从零到应用可访问，以及之后每次发版怎么做。
单应用细节见 `apps/<app>/`，排障速查见 [runbook.md](runbook.md)。

---

## 1. 职责边界

| 内容 | 放在哪 | 例子 |
| --- | --- | --- |
| 应用代码、依赖编排 | 应用仓 | `gyChen-3725/DataAgent`：Java 源码、`infra/compose.yaml`、SQL |
| 发布、反代、服务器初始化 | **本仓** | `apps/dataagent/deploy.sh`、`nginx-site.conf`、`server/bootstrap.sh` |
| 密钥与密码 | 服务器本地 | `infra/.env`（600）、`/etc/dataagent/application.yml`（640） |

判断标准：**"这个应用是什么"** 留在应用仓，**"怎么把它跑起来"** 放这里。新增一个应用只需要在本仓加一个目录，不影响已有应用。

## 2. 目标架构

```
                 Internet
                    │  :80 / :443
                    ▼
            ┌───────────────┐
            │  nginx (宿主)  │
            └───────┬───────┘
          /         │        /charts/
                    ▼
      127.0.0.1:8889          127.0.0.1:19000
   ┌──────────────────┐      ┌──────────────┐
   │ DataAgent (JAR)  │      │ MinIO (容器) │
   │ systemd 托管      │      └──────────────┘
   └────────┬─────────┘
            │ 127.0.0.1
   ┌────────▼──────────────────────────────────┐
   │ docker compose：mysql / redis / pgvector   │
   │                 mcp-echarts / minio        │
   └───────────────────────────────────────────┘
```

除 nginx 的 80/443 外，所有端口都只绑定在 `127.0.0.1`。

| 端口 | 归属 | 用途 | 对外 |
| --- | --- | --- | --- |
| 80 / 443 | 宿主 nginx | 网站入口 | ✅ |
| 8889 | Java 应用 | 静态前端 + REST + SSE | ❌ |
| 3306 | mysql 容器 | 主库 | ❌ |
| 6379 | redis 容器 | 会话、缓存 | ❌ |
| 5433 → 5432 | pgvector 容器 | 向量库 | ❌ |
| 19000 / 19001 | minio 容器 | 对象存储 API / 控制台 | ❌ |
| 3033 | mcp-echarts | 图表 MCP 服务（与 minio 共用网络空间） | ❌ |

## 3. 服务器要求

- Ubuntu 24.04 LTS，2 核 4G 起步（JVM 约 1G + 容器约 1.5G），磁盘 40G+
- 有公网 IP，安全组只放行 **22 / 80 / 443**
- 需要 Docker Engine 24+ 与 Compose v2（bootstrap 不负责安装，需先用官方脚本装好）
- 域名（可选）：大陆服务器用域名对外需要先备案

## 4. 首次初始化

```bash
git clone https://github.com/gyChen-3725/ops.git ~/ops
sudo bash ~/ops/server/bootstrap.sh
```

`bootstrap.sh` 的行为（全部幂等）：

| 步骤 | 说明 |
| --- | --- |
| 装基础软件 | ca-certificates、git、nginx、python3、openjdk-21-jre-headless、maven |
| Docker 镜像源 | 仅当 `/etc/docker/daemon.json` 不存在时写入 `server/docker-daemon.json`（腾讯云内网加速器） |
| Maven 镜像 | 仅当 `~/.m2/settings.xml` 不存在时写入阿里云源 |
| nginx | `enable --now` 并 `nginx -t` 自检 |

它**不会**：安装 Docker、覆盖已有 daemon.json、改防火墙、部署任何应用。

初始化后手工确认：

```bash
docker --version && docker compose version
java -version            # 需要 21
docker info | grep -A4 'Registry Mirrors'
```

## 5. 应用首次部署（以 dataagent 为例）

### 5.1 中间件

```bash
git clone https://github.com/gyChen-3725/DataAgent.git ~/apps/DataAgentProject/DataAgent
cd ~/apps/DataAgentProject/DataAgent/infra

cp .env.example .env && chmod 600 .env
sudo nano .env                    # 改掉 5 个示例密码

sudo docker compose config --quiet
sudo docker compose pull          # mysql / redis / pgvector
sudo docker compose build         # minio / minio-init / mcp-echarts
sudo docker compose up -d
sudo docker compose ps -a
```

预期：四个服务 `healthy`，`minio-init` 为 `Exited (0)`。
`mysql` 首次启动要导入 `infra/sql/init.sql`，`healthy` 需要 1～2 分钟。

> 若 `docker pull` 报 `connection refused` 或解析到异常 IP，是国内 DNS 污染，先看 [runbook.md 第 1 节](runbook.md)。

### 5.2 系统用户与目录

```bash
cd ~/apps/DataAgentProject/DataAgent

id -u dataagent >/dev/null 2>&1 || sudo useradd --system \
  --home-dir /var/lib/dataagent --shell /usr/sbin/nologin dataagent

sudo install -d -m 0755 /opt/dataagent
sudo install -d -o dataagent -g dataagent -m 0750 \
  /var/lib/dataagent /var/lib/dataagent/skills /var/lib/dataagent/agentscope-state

sudo cp -a skills/. /var/lib/dataagent/skills/
sudo chown -R dataagent:dataagent /var/lib/dataagent
```

### 5.3 应用配置

```bash
sudo install -d -o root -g dataagent -m 0750 /etc/dataagent
sudo install -o root -g dataagent -m 0640 \
  app/src/main/resources/application-example.yml /etc/dataagent/application.yml
sudo nano /etc/dataagent/application.yml
```

必改项（完整键值见应用仓 `docs/embedding.md` 第 3 节）：

| 配置 | 值 |
| --- | --- |
| `server.address` | `127.0.0.1` |
| `spring.datasource.password` | `.env` 的 `MYSQL_PASSWORD` |
| `spring.data.redis.password` | `.env` 的 `REDIS_PASSWORD` |
| `embeddings.store.password` | `.env` 的 `POSTGRES_PASSWORD` |
| `minio.access-key` / `secret-key` | `.env` 的 `MINIO_ROOT_USER` / `MINIO_ROOT_PASSWORD` |
| `skills.directory` | `/var/lib/dataagent/skills` |
| `agentscope.state-directory` | `/var/lib/dataagent/agentscope-state` |
| `data-agent.chart.mcp-url` | `http://127.0.0.1:3033/mcp` |
| 模型 `api-key` | DeepSeek / DashScope 真实 Key |

### 5.4 systemd 与 nginx

```bash
sudo install -m 0644 ~/ops/apps/dataagent/dataagent.service /etc/systemd/system/dataagent.service
sudo systemctl daemon-reload

sudo apt install -y nginx
sudo install -m 0644 ~/ops/apps/dataagent/nginx-site.conf /etc/nginx/sites-available/dataagent
sudo ln -sf /etc/nginx/sites-available/dataagent /etc/nginx/sites-enabled/dataagent
sudo rm -f /etc/nginx/sites-enabled/default
sudo nginx -t && sudo systemctl reload nginx
```

### 5.5 首次发布

```bash
bash ~/ops/apps/dataagent/deploy.sh
curl -I http://127.0.0.1:8889/login.html      # 期望 200
curl -I http://127.0.0.1/                     # 经 nginx，期望 200
```

## 6. 日常发布

```bash
cd ~/ops && git pull --ff-only
bash apps/dataagent/deploy.sh
```

脚本流程：`git pull`（应用仓）→ `mvn -pl app -am -DskipTests clean package` → 备份旧 JAR
（保留 5 份）→ `install` 到 `/opt/dataagent/app.jar` → `systemctl restart dataagent` →
轮询健康检查 60 秒 → 失败自动回滚并退出 1。

| 场景 | 命令 |
| --- | --- |
| 不拉代码，只重建 | `SKIP_PULL=1 bash apps/dataagent/deploy.sh` |
| 用外部 JAR（服务器没 Maven） | `SKIP_BUILD=1 JAR_SRC=/tmp/DataAgent-1.0.1.jar bash apps/dataagent/deploy.sh` |
| 自定义健康检查 | `HEALTH_URL=http://127.0.0.1:8889/ bash apps/dataagent/deploy.sh` |
| 手工回滚 | `sudo install -m 0644 /opt/dataagent/app.jar.bak-<时间戳> /opt/dataagent/app.jar && sudo systemctl restart dataagent` |

备份列表：`ls -1t /opt/dataagent/app.jar.bak-* | head`

## 7. 路径约定

| 项 | 路径 | 属主/权限 |
| --- | --- | --- |
| ops 仓 | `~/ops` | ubuntu |
| 应用代码 | `~/apps/DataAgentProject/DataAgent` | ubuntu |
| 运行时 JAR | `/opt/dataagent/app.jar` | root:root 0644 |
| 应用配置 | `/etc/dataagent/application.yml` | root:dataagent 0640 |
| 应用数据 | `/var/lib/dataagent` | dataagent 0750 |
| 中间件密码 | `~/apps/.../infra/.env` | ubuntu 0600 |
| 数据卷 | `docker volume ls` 中的 `dataagent_*` | docker 管理 |

## 8. 安全基线

- 安全组只放 22/80/443；应用与中间件端口保持 `127.0.0.1`。
- 首次登录后立即改 `admin` 密码，并清理示例账号（`mgr_test`、`*_sales`、`*_analyst`）。
- 配置文件权限 640，`.env` 权限 600，都不进 Git。
- 对外提供 HTTPS 后再考虑开放访问；证书用 `certbot --nginx` 自动续期。
- 数据库目前没有自动备份，正式使用前应加 `mysqldump` 定时任务并异地保存。

## 9. 新增一个应用

1. 在 `apps/<name>/` 放 `deploy.sh`（可复制 dataagent 的，改 `APP_DIR`/`JAR_*`/`SERVICE`/`HEALTH_URL`）与站点配置；
2. 若需要单独的 systemd 单元，一并放在该目录；
3. 复制 `.github/workflows/deploy-dataagent.yml`，改 secrets 前缀与路径；
4. 在本仓 README 的「当前纳管的应用」表登记；
5. 服务器上按同样的路径约定建立目录即可，不需要为每个应用改 bootstrap。

## 10. 故障速查

完整清单见 [runbook.md](runbook.md)，最常见的三条：

| 现象 | 先查 |
| --- | --- |
| `docker pull` 超时 / connection refused | `curl -4 -s -o /dev/null -w '%{http_code}\n' https://mirror.ccs.tencentyun.com/v2/` |
| `address already in use` | `sudo ss -lptn 'sport = :3306'`（同理 6379/5433/19000） |
| 发布后 502 | `sudo systemctl status dataagent`、`journalctl -u dataagent -n 50` |
