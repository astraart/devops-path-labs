#!/usr/bin/env bash
# Проверка практики «pgBackRest: бэкапы PostgreSQL в S3 и возврат на момент» (real.pgbackrest).
# Только читает: pgbackrest info, SELECT и SHOW через psql, права и содержимое файлов в ~/lab-pgbackrest.
# Нужен sudo: pgbackrest и psql работают от пользователя postgres.
# Прогон 2026-12-22: Ubuntu 24.04, PostgreSQL 16, pgBackRest 2.50, репозиторий в Garage 2.6.0 за nginx 1.30.8 — шаги дословно, 7/7.
# Негативные проверки: хранилище остановлено — ✗ 0, 1; другое число в drill.txt — ✗ 4; invalid в verify.txt — ✗ 5;
# pgbackrest.conf с правами 644 — ✗ 6.
# Запуск: ./labs/real.pgbackrest/check.sh ЧИСЛО
set -euo pipefail
# shellcheck source=../../lib/common.sh
source "$(dirname "$0")/../../lib/common.sh"
lab_init real.pgbackrest "$@"

DIR="$H/lab-pgbackrest"
CONF=/etc/pgbackrest/pgbackrest.conf

pg() { (cd / && sudo -u postgres timeout 30 "$@" </dev/null 2>/dev/null); }
p() { pg psql -p "$1" -d "$2" -Atqc "$3"; }
num() { tr -dc '0-9' <"$DIR/$1"; }

repo() {
    pg pgbackrest --stanza=lab --log-level-console=off --output=json info | python3 -c '
import json, sys
s = json.load(sys.stdin)[0]
full = [b for b in s["backup"] if b["type"] == "full" and not b["error"]]
sys.exit(not (s["status"]["code"] == 0 and s["cipher"] == "aes-256-cbc" and len(full) == 2))'
}
archiving() {
    local queue
    [[ "$(p 5433 postgres 'SHOW archive_mode')" == on ]] || return 1
    [[ "$(p 5433 postgres 'SHOW archive_command')" == *"--stanza=lab archive-push"* ]] || return 1
    [[ -n "$(p 5433 postgres 'SELECT last_archived_time FROM pg_stat_archiver')" ]] || return 1
    queue="$(pg ls /var/lib/postgresql/16/lab/pg_wal/archive_status)" || return 1
    ! grep -q 'ready$' <<<"$queue"
}
pitr() {
    [[ "$(num before.txt)" -ge 200001 && "$(num before.txt)" == "$(num after.txt)" && -s "$DIR/moment.txt" ]]
}
timeline() {
    local t
    t="$(p 5433 postgres 'SELECT timeline_id FROM pg_control_checkpoint()')"
    [[ "$t" =~ ^[0-9]+$ && "$t" -ge 2 ]]
}
drill() {
    [[ "$(num live.txt)" -gt "$(num after.txt)" && "$(num live.txt)" == "$(num drill.txt)" ]] || return 1
    [[ "$(p 5434 shop 'SELECT count(*) FROM orders')" == "$(num drill.txt)" ]] || return 1
    [[ "$(p 5434 postgres 'SHOW archive_mode')" == off ]]
}
verified() {
    grep -q '^status: ok' "$DIR/verify.txt" || return 1
    [[ "$(grep -c 'backup: .*status: valid' "$DIR/verify.txt")" == 2 ]] || return 1
    ! grep -Eq 'status: (error|invalid)' "$DIR/verify.txt"
}
secrets() {
    [[ "$(pg stat -c '%a %U' "$CONF")" == "640 postgres" && "$(stat -c %a "$DIR/.env")" == 600 ]] || return 1
    # пароль шифрования сохранён и вне конфига базы — без него бэкапы не открыть
    [[ "$(pg sed -n 's/^repo1-cipher-pass=//p' "$CONF")" == "$(sed -n 's/^PGBR_CIPHER_PASS=//p' "$DIR/.env")" ]]
}

check 0 "репозиторий: status ok, шифрование aes-256-cbc, два полных бэкапа" repo
check 1 "журналы уходят в архив, очереди нет" archiving
check 2 "удалённая таблица вернулась на момент перед DROP" pitr
check 3 "новая линия времени: восстановление на момент было" timeline
check 4 "учебное восстановление: drill совпал с рабочей базой, архив у него выключен" drill
check 5 "verify: репозиторий и оба бэкапа без ошибок" verified
check 6 "ключи и пароль шифрования закрыты правами" secrets
lab_finish
