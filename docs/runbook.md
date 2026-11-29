# 发布与排障手册

## 发布

```bash
ssh ubuntu@<server>
cd ~/ops && git pull --ff-only
bash apps/dataagent/deploy.sh
```

脚本行为：`git pull`（应用仓）→ `mvn -pl app -am -DskipTests clean package` → 备份现有
`/opt/dataagent/app.jar`（保留最近 5 份）→ 安装新包 → `systemctl restart dataagent` →
轮询 `http://127.0.0.1:8889/login.html` 最多 60 秒；失败则自动回滚到备份并退出 1。

常用变体：

| 场景 | 命令 |
| --- | --- |
| 不拉代码，只重新构建 | `SKIP_PULL=1 bash apps/dataagent/deploy.sh` |
| 用传上来的 JAR（服务器没装 Maven） | `SKIP_BUILD=1 JAR_SRC=/tmp/DataAgent-1.0.1.jar bash apps/dataagent/deploy.sh` |
| 改健康检查地址 | `HEALTH_URL=http://127.0.0.1:8889/ bash apps/dataagent/deploy.sh` |

## 回滚

脚本会自动回滚。手工回滚：

```bash
sudo ls -1t /opt/dataagent/app.jar.bak-* | head
sudo install -m 0644 /opt/dataagent/app.jar.bak-<时间戳> /opt/dataagent/app.jar
sudo systemctl restart dataagent
```

## 日志

```bash
sudo journalctl -u dataagent -n 100 --no-pager   # 应用
sudo journalctl -u dataagent -f                  # 跟踪
cd ~/apps/DataAgentProject/DataAgent/infra
sudo docker compose logs --tail=100 mysql        # 中间件
```

## 配置文件

| 文件 | 说明 |
| --- | --- |
| `/etc/dataagent/application.yml` | 应用运行时配置，由 systemd 的 `--spring.config.location` 指定，改完必须 `systemctl restart dataagent` |
| `~/apps/DataAgentProject/DataAgent/infra/.env` | 中间件密码，`docker compose up -d` 才生效 |
| `~/ops/apps/dataagent/nginx-site.conf` | 站点配置，改完 `nginx -t && systemctl reload nginx` |

**注意**：`spring.config.location` 是「替换」而非「追加」，JAR 内的配置不会参与，所有项都要写在 `/etc/dataagent/application.yml` 里。

## 常见故障

### 1. `docker pull` 报 `connection refused` / 解析到奇怪 IP

DNS 被污染。确认加速器可用：

```bash
curl -4 -s -o /dev/null -w '%{http_code}\n' https://mirror.ccs.tencentyun.com/v2/
```

`200`/`401` 为可用。修正 `/etc/docker/daemon.json` 后 `systemctl restart docker`，用
`docker info | grep -A4 'Registry Mirrors'` 确认生效。

### 2. `docker compose up` 报 `address already in use`

宿主机已有同名服务。查占用：

```bash
sudo ss -lptn 'sport = :3306'     # 或 6379 / 5433 / 19000
```

本机曾因 apt 安装的 `mysql.service`、`redis-server` 占用 3306/6379，处理方式是
`systemctl disable --now mysql` 与 `systemctl disable --now redis-server`。

### 3. 应用启动失败

| 日志关键字 | 原因 |
| --- | --- |
| `Access denied for user 'data_agent'` | `.env` 密码与数据库不一致（数据卷只在首次初始化时读取 `.env`） |
| `Communications link failure` | MySQL 容器未就绪，先等 `healthy` |
| `Port 8889 was already in use` | 端口被占，`ss -lptn 'sport = :8889'` 查 |
| `NoSuchFileException ... skills` | `skills.directory` 路径或属主不对 |

### 4. 图表图片裂开

`mcp-echarts` 返回的地址写死为 `http://localhost:19000/...`，由 nginx 的 `sub_filter`
改写成同域 `/charts/`。检查：

- 浏览器 Network 里图片请求是否为 `http://<域名或IP>/charts/data-agent-charts/...`；
- 若仍是 `localhost:19000`，说明 `sub_filter` 没命中，确认它写在 `location /` 里且
  `sub_filter_types` 包含 `text/event-stream`。

### 5. 改了配置没变化

- `/etc/dataagent/application.yml` → `systemctl restart dataagent`
- `infra/.env` / `infra/compose.yaml` → `docker compose up -d`
- `nginx-site.conf` → `nginx -t && systemctl reload nginx`

## 安全基线

- 公网只放行 22、80、443；数据库与 MinIO 端口保持在 `127.0.0.1`。
- `admin/123456` 等示例账号仅限内网验收，对外前必须改密码并清理测试账号。
- `/etc/dataagent/application.yml` 权限 `640 root:dataagent`；`infra/.env` 权限 `600`。
