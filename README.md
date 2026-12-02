# ops

个人服务器运维与发布仓库。**只放「怎么把应用跑起来」，不放应用代码。**

应用代码留在各自的仓库里，DataAgent 的代码在 `gyChen-3725/DataAgent`，这里只引用、不复制。

## 目录结构

| 路径 | 内容 |
| --- | --- |
| `apps/<app>/` | 单个应用的发布脚本、systemd unit、nginx 站点配置 |
| `server/` | 新服务器初始化：基础软件、Docker 镜像源、Maven 镜像源 |
| `.github/workflows/` | 各应用的构建/部署流水线 |
| `docs/deployment.md` | 从零部署一台服务器、应用首次上线、日常发布全流程 |
| `docs/runbook.md` | 发布、回滚、排障手册 |

## 当前纳管的应用

| 应用 | 代码仓 | 运行方式 | 对外入口 |
| --- | --- | --- | --- |
| personal-web | `gyChen-3725/PersonalWeb` | Docker 多阶段构建；Caddy 提供 Astro 静态文件 | nginx `/` → `127.0.0.1:8081` |
| dataagent | `gyChen-3725/DataAgent` | systemd + fat jar；Docker Compose 提供 MySQL/Redis/pgvector/MinIO | nginx `/dataagent/` → `127.0.0.1:8889` |

## 服务器上的路径约定

| 项 | 路径 |
| --- | --- |
| 本运维仓 | `~/ops` |
| 应用代码 | `~/apps/DataAgentProject/DataAgent` |
| 运行时 JAR | `/opt/dataagent/app.jar` |
| 应用配置 | `/etc/dataagent/application.yml` |
| 应用数据（skills / 状态） | `/var/lib/dataagent` |
| 依赖服务 | `~/apps/DataAgentProject/DataAgent/infra` 下的 `docker compose` |
| 个人网站代码 | `~/apps/PersonalWeb` |
| 个人网站容器入口 | `127.0.0.1:8081` |

## 发布一个应用

```bash
ssh ubuntu@<server>
cd ~/ops && git pull --ff-only
bash apps/dataagent/deploy.sh
bash apps/personal-web/deploy.sh
```

DataAgent 脚本会构建、备份并安装 JAR 和内置数据分析技能，然后重启并检查服务。重启或就绪检查失败时，会恢复发布前的文件。PersonalWeb 脚本会构建容器镜像并检查启动，健康检查失败时恢复上一镜像。

首次发布 Olist 版本须先按 [部署手册 5.1.1](docs/deployment.md) 运行 `apps/dataagent/migrate-olist.sh`，完成备份、CSV 导入与默认密码轮换。发布脚本会检查 Olist 订单和活动账号密码。

公网使用同一个 IP：`/` 是个人网站，`/dataagent/` 是 DataAgent。首次切换路由时必须先发布
DataAgent，再部署 PersonalWeb，最后安装并 reload `apps/dataagent/nginx-site.conf`。

## 给新服务器做初始化

```bash
git clone <this-repo> ~/ops
sudo bash ~/ops/server/bootstrap.sh
```

会装上 JDK 21、Maven、nginx，写入 Docker 镜像加速和 Maven 阿里云镜像（仅当目标文件不存在时）。

## 新增一个应用

1. `apps/<name>/` 下放该应用的 `deploy.sh`、systemd unit（或 compose 文件）、nginx 站点配置；
2. 在 `.github/workflows/` 加一条部署流水线，复用 `deploy-dataagent.yml` 的写法；
3. 在 README 的「当前纳管的应用」表里登记；
4. 服务器上不需要额外的目录约定，路径写进该应用的 `deploy.sh` 即可。

PersonalWeb 已按这个约定接入，首次部署见 `apps/personal-web/README.md`。
