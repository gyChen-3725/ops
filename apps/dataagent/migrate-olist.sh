#!/usr/bin/env bash
# 首次将服务器 data_agent 从 Sakila 切换至 Olist。必须由运维手动运行一次。
set -euo pipefail
umask 077

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="${APP_DIR:-$HOME/apps/DataAgentProject/DataAgent}"
CSV_DIR="${CSV_DIR:-$APP_DIR/data/olist}"
BACKUP_DIR="${BACKUP_DIR:-$APP_DIR/data/backup}"
OLIST_DB_PORT="${OLIST_DB_PORT:-3306}"
OLIST_PYTHON="${OLIST_PYTHON:-python3}"

fail() { printf '错误：%s\n' "$*" >&2; exit 1; }
command -v docker >/dev/null || fail '未找到 docker'
[ -x "$OLIST_PYTHON" ] || command -v "$OLIST_PYTHON" >/dev/null || fail "未找到 Python：$OLIST_PYTHON"
[ ! -e /etc/systemd/system/dataagent.service ] || ! systemctl is-active --quiet dataagent || fail '请先停止 dataagent 服务，避免迁移时写入旧表'
[ -f "$APP_DIR/infra/compose.yaml" ] || fail "应用仓目录不正确：$APP_DIR"
[ -f "$APP_DIR/infra/.env" ] || fail "缺少 infra/.env"
for file in olist_customers_dataset.csv olist_geolocation_dataset.csv \
    olist_order_items_dataset.csv olist_order_payments_dataset.csv \
    olist_order_reviews_dataset.csv olist_orders_dataset.csv \
    olist_products_dataset.csv olist_sellers_dataset.csv \
    product_category_name_translation.csv; do
  [ -s "$CSV_DIR/$file" ] || fail "缺少 CSV：$CSV_DIR/$file"
done
"$OLIST_PYTHON" -c 'import pandas, pymysql, yaml' || fail '先在迁移用 Python 环境安装 pandas、pymysql、pyyaml'

cd "$APP_DIR/infra"
docker compose --env-file .env config --quiet
mysql_query() {
  docker compose --env-file .env exec -T mysql sh -c \
    'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql -N -B -uroot data_agent -e "$1"' \
    sh "$1"
}
mysql_query 'SELECT 1' >/dev/null || fail 'MySQL 未就绪'
existing="$(mysql_query "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='data_agent' AND table_name REGEXP '^olist_';")"
[ "$existing" = 0 ] || fail "目标库已有 $existing 张 Olist 表或视图；请先人工核验，脚本不会覆盖它们"

mkdir -p "$BACKUP_DIR"
backup="$BACKUP_DIR/data_agent_before_olist_$(date +%Y%m%d-%H%M%S).sql"
printf '备份当前数据库：%s\n' "$backup"
docker compose --env-file .env exec -T mysql sh -c \
  'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysqldump --single-transaction --routines --triggers --set-gtid-purged=OFF -uroot data_agent' \
  > "$backup"
[ -s "$backup" ] || fail '备份为空，停止迁移'
printf '备份完成：%s bytes\n' "$(wc -c < "$backup")"

export OLIST_DB_USER=root
export OLIST_DB_PASSWORD
OLIST_DB_PASSWORD="$(docker compose --env-file .env exec -T mysql sh -c 'printf %s "$MYSQL_ROOT_PASSWORD"')"
export OLIST_DB_HOST=127.0.0.1 OLIST_DB_PORT

run_sql() {
  docker compose --env-file .env exec -T mysql sh -c \
    'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql -uroot data_agent' < "$1"
}
printf '创建 Olist 表和权限种子\n'
run_sql "$APP_DIR/infra/sql/olist/01_schema.sql"
run_sql "$APP_DIR/infra/sql/olist/02_permission_seed.sql"
printf '导入 9 个 CSV\n'
cd "$APP_DIR"
"$OLIST_PYTHON" scripts/olist/load_olist.py --data-dir "$CSV_DIR" --port "$OLIST_DB_PORT"
"$OLIST_PYTHON" scripts/olist/check_catalog.py --port "$OLIST_DB_PORT"
"$OLIST_PYTHON" scripts/olist/smoke_queries.py

printf '切换账号和业务表\n'
cd "$APP_DIR/infra"
run_sql "$APP_DIR/infra/sql/olist/03_switch_to_olist.sql"
export OLIST_CREDENTIALS_FILE="$BACKUP_DIR/olist_initial_credentials_$(date +%Y%m%d-%H%M%S).csv"
"$OLIST_PYTHON" "$SCRIPT_DIR/rotate-seed-passwords.py"
old_tables="$(mysql_query "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='data_agent' AND table_name IN ('actor','film','rental','payment');")"
old_owners="$(mysql_query 'SELECT COUNT(*) FROM olist_orders WHERE user_id IN (34,35,36,37);')"
default_passwords="$(mysql_query "SELECT COUNT(*) FROM sys_user WHERE status='ACTIVE' AND password='123456';")"
[ "$old_tables" = 0 ] || fail "旧业务表仍有 $old_tables 张；备份：$backup"
[ "$old_owners" = 0 ] || fail "旧销售归属仍有 $old_owners 行；备份：$backup"
[ "$default_passwords" = 0 ] || fail "仍有 $default_passwords 个活动账号使用默认密码"
printf 'Olist 数据库切换完成。备份：%s\n' "$backup"
printf '请重启 DataAgent，并用 ALL、DEPT、SELF 账号验收权限与脱敏。\n'
