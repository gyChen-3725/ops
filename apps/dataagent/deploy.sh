#!/usr/bin/env bash
# DataAgent 发布脚本：构建 → 备份并安装 JAR 和数据分析技能 → 重启 → 健康检查
#
# 用法（在服务器上，ubuntu 用户）：
#   bash ~/ops/apps/dataagent/deploy.sh
#   SKIP_PULL=1 bash ~/ops/apps/dataagent/deploy.sh
#   SKIP_BUILD=1 JAR_SRC=/tmp/DataAgent-1.0.1.jar bash ~/ops/apps/dataagent/deploy.sh
#
# 依赖：JDK 21、Maven、flock、Docker Compose，当前用户可通过 sudo 操作发布目录和服务。
# 非交互运行（CI）时需为该用户配置免密 sudo，或改用 self-hosted runner。

set -euo pipefail

APP_DIR="${APP_DIR:-$HOME/apps/DataAgentProject/DataAgent}"
JAR_SRC="${JAR_SRC:-$APP_DIR/app/target/DataAgent-1.0.1.jar}"
JAR_DEST="${JAR_DEST:-/opt/dataagent/app.jar}"
SKILLS_DIR="${SKILLS_DIR:-/var/lib/dataagent/skills}"
DATA_ANALYSIS_SKILL_SRC="${DATA_ANALYSIS_SKILL_SRC:-$APP_DIR/skills/data-analysis/SKILL.md}"
SKILL_DEST="$SKILLS_DIR/data-analysis/SKILL.md"
SERVICE="${SERVICE:-dataagent}"
HEALTH_URL="${HEALTH_URL:-http://127.0.0.1:8889/login.html}"
HEALTH_TIMEOUT_SECONDS="${HEALTH_TIMEOUT_SECONDS:-60}"
KEEP_BACKUPS="${KEEP_BACKUPS:-5}"
MVN_ARGS="${MVN_ARGS:--B -pl app -am -DskipTests clean package}"

log() { printf '\n==> %s\n' "$*"; }
die() { printf '\n!! %s\n' "$*" >&2; exit 1; }

[ -d "$APP_DIR" ] || die "项目目录不存在: $APP_DIR"
[[ "$HEALTH_TIMEOUT_SECONDS" =~ ^[1-9][0-9]*$ ]] || die '健康检查时限必须为正整数'
[[ "$KEEP_BACKUPS" =~ ^(0|[1-9][0-9]*)$ ]] || die '备份保留数量必须为非负整数'

cd "$APP_DIR"
exec 9<.
flock -n 9 || die '已有发布在运行，或无法取得发布锁'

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
[ -s "$DATA_ANALYSIS_SKILL_SRC" ] || die "缺少内置数据分析技能: $DATA_ANALYSIS_SKILL_SRC"
jar_entries="$(jar tf "$JAR_SRC")" || die '无法读取发布 JAR'
if printf '%s\n' "$jar_entries" | grep -x 'BOOT-INF/classes/application.yml' >/dev/null; then
  die 'JAR 内包含本地 application.yml；请确认构建已排除私有配置后重新打包'
fi

# 发布仓库必须面对已迁移的 Olist 数据库；旧演示密码不能随公网服务上线。
db_query() {
  (cd "$APP_DIR/infra" && docker compose --env-file .env exec -T mysql sh -c \
    'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql -N -B -uroot data_agent -e "$1"' sh "$1")
}
[ -f "$APP_DIR/infra/.env" ] || die '缺少 infra/.env'
order_count="$(db_query 'SELECT COUNT(*) FROM olist_orders;')" || die '无法检查 Olist 数据库；请先运行迁移脚本'
[ "$order_count" -gt 0 ] || die 'Olist 订单为空；请先完成数据迁移'
default_password_count="$(db_query "SELECT COUNT(*) FROM sys_user WHERE status='ACTIVE' AND password='123456';")" || die '无法检查活动账号密码'
[ "$default_password_count" = 0 ] || die "还有 $default_password_count 个活动账号使用默认密码，请先更换或停用"

STAMP="$(date +%Y%m%d-%H%M%S)-$$"
JAR_BACKUP="$JAR_DEST.bak-$STAMP"
SKILL_BACKUP="$JAR_BACKUP.skill"
JAR_STAGED="$JAR_DEST.new-$STAMP"
SKILL_STAGED="$SKILL_DEST.new-$STAMP"
jar_swapped=0
skill_swapped=0

wait_for_health() {
  local deadline=$((SECONDS + HEALTH_TIMEOUT_SECONDS)) remaining code=''
  log "健康检查 $HEALTH_URL（最多 $HEALTH_TIMEOUT_SECONDS 秒）"
  while (( SECONDS < deadline )); do
    if systemctl is-active --quiet "$SERVICE"; then
      remaining=$((deadline - SECONDS))
      (( remaining > 0 )) || break
      code="$(curl -s -o /dev/null -m "$((remaining < 3 ? remaining : 3))" -w '%{http_code}' "$HEALTH_URL" || true)"
      [ "$code" != 200 ] || return 0
    fi
    remaining=$((deadline - SECONDS))
    (( remaining <= 0 )) || sleep "$((remaining < 2 ? remaining : 2))"
  done
  printf '\n健康检查失败（最后一次状态码: %s）\n' "${code:-无响应}" >&2
  return 1
}

restore_file() {
  local backup="$1" staged="$2" destination="$3"
  if sudo test -f "$backup"; then
    sudo cp -a -- "$backup" "$staged" && sudo mv -fT -- "$staged" "$destination"
  else
    sudo rm -f -- "$destination"
  fi
}

rollback() {
  local failed=0
  log '恢复发布前的 JAR 和内置数据分析技能'
  if ! sudo systemctl stop "$SERVICE"; then
    printf '回滚前停止服务失败，继续恢复文件\n' >&2
    failed=1
  fi
  if (( jar_swapped )); then
    restore_file "$JAR_BACKUP" "$JAR_STAGED" "$JAR_DEST" || failed=1
  fi
  if (( skill_swapped )); then
    restore_file "$SKILL_BACKUP" "$SKILL_STAGED" "$SKILL_DEST" || failed=1
  fi
  if (( failed )); then
    printf '回滚未完成。备份前缀：%s\n' "$JAR_BACKUP" >&2
  elif sudo test -f "$JAR_DEST"; then
    if sudo systemctl restart "$SERVICE" && wait_for_health; then
      printf '\n已回滚到上一版本。备份前缀：%s\n' "$JAR_BACKUP"
    else
      printf '\n已恢复上一版文件，服务未通过回滚后的健康检查。备份前缀：%s\n' "$JAR_BACKUP" >&2
    fi
  else
    printf '\n已恢复首次发布前的文件状态，服务已停止。\n'
  fi
  die "发布失败，排查日志：sudo journalctl -u $SERVICE -n 100 --no-pager"
}

prune_backups() {
  local entry kept=0
  local -a backups=()
  for entry in "$JAR_DEST".bak-*; do
    [ -f "$entry" ] || continue
    backups+=("${entry%.skill}")
  done
  (( ${#backups[@]} )) || return 0
  while IFS= read -r -d '' entry; do
    kept=$((kept + 1))
    if (( kept > KEEP_BACKUPS )); then
      sudo rm -f -- "$entry" "$entry.skill" || return 1
    fi
  done < <(printf '%s\0' "${backups[@]}" | LC_ALL=C sort -zru)
}

log '备份当前 JAR 和数据分析技能'
if sudo test -f "$JAR_DEST"; then sudo cp -a -- "$JAR_DEST" "$JAR_BACKUP"; fi
if sudo test -f "$SKILL_DEST"; then sudo cp -a -- "$SKILL_DEST" "$SKILL_BACKUP"; fi

trap 'sudo rm -f -- "$JAR_STAGED" "$SKILL_STAGED" || true' EXIT
sudo install -d -o dataagent -g dataagent -m 0750 -- "$(dirname -- "$SKILL_DEST")"
sudo install -m 0644 -- "$JAR_SRC" "$JAR_STAGED"
sudo install -o dataagent -g dataagent -m 0640 -- "$DATA_ANALYSIS_SKILL_SRC" "$SKILL_STAGED"

log '安装同一版本的 JAR 和数据分析技能'
sudo mv -fT -- "$JAR_STAGED" "$JAR_DEST"
jar_swapped=1
if ! sudo mv -fT -- "$SKILL_STAGED" "$SKILL_DEST"; then
  rollback
fi
skill_swapped=1

log "重启服务 $SERVICE"
if ! sudo systemctl restart "$SERVICE" || ! wait_for_health; then
  rollback
fi

prune_backups || printf '发布已通过健康检查，旧备份清理失败，请核对备份目录\n' >&2
printf '\n✅ 发布成功，服务已就绪。建议按手册完成业务验收。\n'
