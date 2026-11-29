# PersonalWeb 运维说明

## 运行方式

- 应用仓：默认 `gyChen-3725/PersonalWeb`；
- 服务器代码目录：`~/apps/PersonalWeb`；
- 容器：`personal-web-site`，Caddy 提供 Astro 静态文件；
- 宿主机监听：`127.0.0.1:8081`；
- 公网入口：宿主机 nginx 的 `/`；DataAgent 使用同一 IP 下的 `/dataagent/`。

## 首次部署

```bash
git clone https://github.com/gyChen-3725/PersonalWeb.git ~/apps/PersonalWeb
cp ~/apps/PersonalWeb/deploy/.env.example ~/apps/PersonalWeb/deploy/.env
bash ~/ops/apps/personal-web/deploy.sh
```

统一 nginx 配置位于 `apps/dataagent/nginx-site.conf`。第一次从“DataAgent 占根路径”切到统一入口时，
顺序不能颠倒：先发布新版 DataAgent，再执行上面的 PersonalWeb 部署，最后安装 nginx 配置：

```bash
sudo install -m 0644 ~/ops/apps/dataagent/nginx-site.conf /etc/nginx/sites-available/dataagent
sudo ln -sf /etc/nginx/sites-available/dataagent /etc/nginx/sites-enabled/dataagent
sudo rm -f /etc/nginx/sites-enabled/default /etc/nginx/sites-enabled/personal-web
sudo nginx -t && sudo systemctl reload nginx
```

## 验收

```bash
curl -I http://127.0.0.1:8081/
curl -I http://127.0.0.1/
curl -I http://127.0.0.1/dataagent/login.html
docker compose -f ~/apps/PersonalWeb/deploy/docker-compose.yml ps
```

前三次请求都应返回成功响应。公网入口分别为 `http://<服务器IP>/` 和
`http://<服务器IP>/dataagent/`，无需域名。

## 日常发布

```bash
cd ~/ops && git pull --ff-only
bash apps/personal-web/deploy.sh
```

脚本会保留发布前的 Docker 镜像；健康检查失败时自动回滚。

## 排障

```bash
docker compose -f ~/apps/PersonalWeb/deploy/docker-compose.yml logs --tail=100 site
curl -I http://127.0.0.1:8081/
sudo nginx -t
sudo tail -n 100 /var/log/nginx/error.log
```
