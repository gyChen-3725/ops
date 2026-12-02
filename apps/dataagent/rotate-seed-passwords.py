#!/usr/bin/env python3
"""Replace active demo passwords with unique secrets during first Olist deployment."""

import csv
import os
import secrets
import sys
from pathlib import Path

import pymysql


def main() -> None:
    output = Path(os.environ["OLIST_CREDENTIALS_FILE"])
    output.parent.mkdir(parents=True, exist_ok=True)
    connection = pymysql.connect(
        host=os.getenv("OLIST_DB_HOST", "127.0.0.1"),
        port=int(os.getenv("OLIST_DB_PORT", "3306")),
        user=os.environ["OLIST_DB_USER"],
        password=os.environ["OLIST_DB_PASSWORD"],
        database="data_agent",
        autocommit=False,
    )
    created = False
    try:
        with connection.cursor() as cursor:
            cursor.execute(
                "SELECT id, username FROM sys_user "
                "WHERE status='ACTIVE' AND password='123456' ORDER BY id FOR UPDATE"
            )
            users = cursor.fetchall()
            with output.open("x", encoding="utf-8", newline="") as file:
                created = True
                os.chmod(output, 0o600)
                writer = csv.writer(file)
                writer.writerow(["username", "temporary_password"])
                for user_id, username in users:
                    password = secrets.token_urlsafe(24)
                    writer.writerow([username, password])
                    cursor.execute(
                        "UPDATE sys_user SET password=%s WHERE id=%s", (password, user_id)
                    )
                file.flush()
                os.fsync(file.fileno())
        connection.commit()
        print(f"已为 {len(users)} 个活动账号更换默认密码；凭据文件：{output}")
    except Exception:
        connection.rollback()
        if created:
            print(f"请核对数据库与凭据文件后再处理：{output}", file=sys.stderr)
        raise
    finally:
        connection.close()


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        print(f"密码轮换失败：{error}", file=sys.stderr)
        sys.exit(1)
