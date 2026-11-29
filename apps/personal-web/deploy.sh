#!/usr/bin/env bash
# PersonalWeb 发布脚本：拉代码 → 构建镜像 → 启动 → 健康检查 → 失败回滚镜像
#
# 用法（在服务器上，ubuntu 用户）：
#   bash ~/ops/apps/personal-web/deploy.sh
#   SKIP_PULL=1 bash ~/ops/apps/personal-web/deploy.sh
#   SKIP_BUILD=1 bash ~/ops/apps/personal-web/deploy.sh

set -euo pipefail

APP_DIR="${APP_DIR:-$HOME/apps/PersonalWeb}"
COMPOSE_FILE="${COMPOSE_FILE:-$APP_DIR/deploy/docker-compose.yml}"
ENV_FILE="${ENV_FILE:-$APP_DIR/deploy/.env}"
IMAGE="${IMAGE:-personal-web-site:latest}"
ROLLBACK_IMAGE="${ROLLBACK_IMAGE:-personal-web-site:rollback}"
HEALTH_URL="${HEALTH_URL:-http://127.0.0.1:8081/}"

log() { printf '\n==> %s\n' "$*"; }
die() { printf '\n!! %s\n' "$*" >&2; exit 1; }

command -v git >/dev/null 2>&1 || die "未找到 git"
command -v docker >/dev/null 2>&1 || die "未找到 docker"
docker compose version >/dev/null 2>&1 || die "未找到 docker compose v2"
command -v curl >/dev/null 2>&1 || die "未找到 curl"
[ -d "$APP_DIR/.git" ] || die "应用仓不存在: $APP_DIR"
[ -f "$COMPOSE_FILE" ] || die "Compose 文件不存在: $COMPOSE_FILE"

COMPOSE_ARGS=(-f "$COMPOSE_FILE")
if [ -f "$ENV_FILE" ]; then
  COMPOSE_ARGS=(--env-file "$ENV_FILE" -f "$COMPOSE_FILE")
fi

cd "$APP_DIR"

if [ "${SKIP_PULL:-0}" != "1" ]; then
  log "拉取最新代码"
  git pull --ff-only
  git --no-pager log --oneline -1
fi

HAD_BACKUP=0
if docker image inspect "$IMAGE" >/dev/null 2>&1; then
  log "保留当前镜像用于失败回滚"
  docker tag "$IMAGE" "$ROLLBACK_IMAGE"
  HAD_BACKUP=1
fi

if [ "${SKIP_BUILD:-0}" != "1" ]; then
  log "构建 PersonalWeb 镜像"
  docker compose "${COMPOSE_ARGS[@]}" build --pull site
else
  docker image inspect "$IMAGE" >/dev/null 2>&1 || die "SKIP_BUILD=1，但镜像不存在: $IMAGE"
fi

log "启动站点容器"
docker compose "${COMPOSE_ARGS[@]}" up -d --no-deps site

log "健康检查 $HEALTH_URL（最多 60 秒）"
code=""
for _ in $(seq 1 30); do
  code="$(curl -s -o /dev/null -m 3 -w '%{http_code}' "$HEALTH_URL" || true)"
  if [ "$code" = "200" ]; then
    docker compose "${COMPOSE_ARGS[@]}" ps
    printf '\n✅ PersonalWeb 发布成功\n'
    exit 0
  fi
  sleep 2
done

printf '\n❌ 健康检查失败（最后一次状态码: %s）\n' "${code:-无响应}"

if [ "$HAD_BACKUP" = "1" ]; then
  log "回滚到上一版镜像"
  docker tag "$ROLLBACK_IMAGE" "$IMAGE"
  docker compose "${COMPOSE_ARGS[@]}" up -d --no-deps --force-recreate site
  printf '\n已回滚。排查：docker compose -f %s logs --tail=100 site\n' "$COMPOSE_FILE"
else
  printf '\n首次部署没有可用回滚镜像，请检查容器日志。\n'
fi

exit 1
