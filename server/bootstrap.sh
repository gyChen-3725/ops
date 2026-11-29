#!/usr/bin/env bash
# 新服务器初始化：基础软件 + Docker 镜像加速 + Maven 镜像 + nginx
# 用法： sudo bash ~/ops/server/bootstrap.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET_USER="${SUDO_USER:-ubuntu}"
TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"

[ "$(id -u)" -eq 0 ] || { echo "请用 sudo 运行： sudo bash $0"; exit 1; }

echo "==> 基础软件"
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y \
  ca-certificates curl git nginx python3 openjdk-21-jre-headless maven

echo "==> Docker 镜像加速"
if ! command -v docker >/dev/null 2>&1; then
  echo "!! 未检测到 docker，请先按 https://docs.docker.com/engine/install/ubuntu/ 安装后重跑"
elif [ -f /etc/docker/daemon.json ]; then
  echo "已存在 /etc/docker/daemon.json，跳过（如需覆盖请先手动备份）："
  cat /etc/docker/daemon.json
else
  install -d -m 0755 /etc/docker
  install -m 0644 "$HERE/docker-daemon.json" /etc/docker/daemon.json
  systemctl daemon-reload
  systemctl restart docker
  echo "已写入 Docker 镜像加速"
fi

echo "==> Maven 阿里云镜像"
if [ -f "$TARGET_HOME/.m2/settings.xml" ]; then
  echo "已存在 $TARGET_HOME/.m2/settings.xml，跳过"
else
  install -d -o "$TARGET_USER" -g "$TARGET_USER" -m 0755 "$TARGET_HOME/.m2"
  install -o "$TARGET_USER" -g "$TARGET_USER" -m 0644 "$HERE/maven-settings.xml" "$TARGET_HOME/.m2/settings.xml"
  echo "已写入 $TARGET_HOME/.m2/settings.xml"
fi

echo "==> nginx"
systemctl enable --now nginx
nginx -t

echo "==> 防火墙状态"
ufw status || true

cat <<'EOF'

完成。后续步骤：
  1. 部署应用：      bash ~/ops/apps/dataagent/deploy.sh
  2. 安装站点配置：  sudo install -m 0644 ~/ops/apps/dataagent/nginx-site.conf /etc/nginx/sites-available/dataagent
                     sudo ln -sf /etc/nginx/sites-available/dataagent /etc/nginx/sites-enabled/dataagent
                     sudo rm -f /etc/nginx/sites-enabled/default
                     sudo nginx -t && sudo systemctl reload nginx
  3. 腾讯云安全组放行 80（以及以后的 443），不要放行 8889/3306/6379/5433/19000
EOF
