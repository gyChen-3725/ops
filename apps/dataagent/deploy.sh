#!/usr/bin/env bash
# DataAgent 发布脚本：拉代码 → 构建 → 备份 → 安装 → 重启 → 健康检查 → 失败回滚
#
# 用法（在服务器上，ubuntu 用户）：
#   bash ~/ops/apps/dataagent/deploy.sh
#   SKIP_PULL=1 bash ~/ops/apps/dataagent/deploy.sh
#   SKIP_BUILD=1 JAR_SRC=/tmp/DataAgent-1.0.1.jar bash ~/ops/apps/dataagent/deploy.sh
#
# 依赖：服务器已安装 JDK 21 + Maven，且当前用户对 install/systemctl restart 有 sudo 权限。
# 非交互运行（CI）时需为该用户配置免密 sudo，或改用 self-hosted runner。

set -euo pipefail

APP_DIR="${APP_DIR:-$HOME/apps/DataAgentProject/DataAgent}"
JAR_SRC="${JAR_SRC:-$APP_DIR/app/target/DataAgent-1.0.1.jar}"
JAR_DEST="${JAR_DEST:-/opt/dataagent/app.jar}"
SERVICE="${SERVICE:-dataagent}"
HEALTH_URL="${HEALTH_URL:-http://127.0.0.1:8889/login.html}"
KEEP_BACKUPS="${KEEP_BACKUPS:-5}"
MVN_ARGS="${MVN_ARGS:--B -pl app -am -DskipTests clean package}"

log() { printf '\n==> %s\n' "$*"; }
die() { printf '\n!! %s\n' "$*" >&2; exit 1; }

[ -d "$APP_DIR" ] || die "项目目录不存在: $APP_DIR"

cd "$APP_DIR"

if [ "${SKIP_PULL:-0}" != "1" ]; then
  log "拉取最新代码"
  git pull --ff-only
  git --no-pager log --oneline -1
fi

if [ "${SKIP_BUILD:-0}" != "1" ]; then
  command -v mvn >/dev/null 2>&1 || die "未找到 mvn，请先安装 maven，或用 SKIP_BUILD=1 走本地构建"
  log "构建 JAR（$MVN_ARGS）"
  # shellcheck disable=SC2086
  mvn $MVN_ARGS
fi

[ -f "$JAR_SRC" ] || die "构建产物不存在: $JAR_SRC"

STAMP="$(date +%Y%m%d-%H%M%S)"
if sudo test -f "$JAR_DEST"; then
  log "备份当前 JAR"
  sudo cp -a "$JAR_DEST" "$JAR_DEST.bak-$STAMP"
  sudo bash -c "ls -1t '$JAR_DEST'.bak-* 2>/dev/null | tail -n +$((KEEP_BACKUPS + 1)) | xargs -r rm -f"
  BACKUP="$JAR_DEST.bak-$STAMP"
else
  BACKUP=""
fi

log "安装新 JAR 到 $JAR_DEST"
sudo install -m 0644 "$JAR_SRC" "$JAR_DEST"

log "重启服务 $SERVICE"
sudo systemctl restart "$SERVICE"

log "健康检查 $HEALTH_URL（最多 60 秒）"
code=""
for _ in $(seq 1 30); do
  code="$(curl -s -o /dev/null -m 3 -w '%{http_code}' "$HEALTH_URL" || true)"
  if [ "$code" = "200" ]; then
    printf '\n✅ 发布成功，服务已就绪\n'
    exit 0
  fi
  sleep 2
done

printf '\n❌ 健康检查失败（最后一次状态码: %s）\n' "${code:-无响应}"

if [ -n "$BACKUP" ]; then
  log "回滚到 $BACKUP"
  sudo install -m 0644 "$BACKUP" "$JAR_DEST"
  sudo systemctl restart "$SERVICE"
  printf '\n已回滚。排查日志： sudo journalctl -u %s -n 100 --no-pager\n' "$SERVICE"
else
  printf '\n没有可用备份，请手动处理。日志： sudo journalctl -u %s -n 100 --no-pager\n' "$SERVICE"
fi
exit 1
