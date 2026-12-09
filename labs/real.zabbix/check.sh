#!/usr/bin/env bash
# Проверка практики «Zabbix 7.0 в Docker Compose: хост, UserParameter и автообнаружение» (real.zabbix).
# Только читает: docker ps, zabbix_get внутри контейнера сервера, SELECT в базе Zabbix (хосты, элементы, проблемы,
# хеш пароля Admin), запрос к localhost.
# Запуск: ./labs/real.zabbix/check.sh ЧИСЛО
set -euo pipefail
# shellcheck source=../../lib/common.sh
source "$(dirname "$0")/../../lib/common.sh"
lab_init real.zabbix "$@"

dk() { docker "$@" 2>/dev/null || as_root docker "$@"; }
# Контейнер службы из проекта Compose zabbix (имя проекта — имя каталога ~/zabbix).
cid() {
    local id
    id="$(dk ps -q --filter label=com.docker.compose.project=zabbix --filter "label=com.docker.compose.service=$1")" || return $?
    [[ -n "$id" ]] && echo "$id"
}
zget() { local c; c="$(cid zabbix-server)" || return $?; dk exec "$c" zabbix_get -s zabbix-agent -k "$1"; }
sql() { local c; c="$(cid postgres)" || return $?; dk exec "$c" psql -U zabbix -d zabbix -Atc "$1"; }

web() { local out; out="$(curl -fsS -m 5 http://127.0.0.1:8080/)"; grep -q 'Zabbix' <<<"$out"; }
agent_ping() { [[ "$(zget agent.ping)" == "1" ]]; }
userparam() { local out; out="$(zget app.queues.discovery)"; grep -qF '{#QUEUE}' <<<"$out"; }
linked() {
    [[ "$(sql "SELECT count(*) FROM hosts h JOIN hosts_templates ht ON ht.hostid = h.hostid JOIN hosts t ON t.hostid = ht.templateid WHERE h.host = 'web-01' AND t.host = 'Linux by Zabbix agent'")" == "1" ]]
}
discovered() {
    local n
    n="$(sql "SELECT count(*) FROM items i JOIN hosts h ON h.hostid = i.hostid WHERE h.host = 'web-01' AND i.flags = 4 AND i.key_ LIKE 'app.queue.len[%'")" || return $?
    (( n >= 2 ))
}

# Хеш заводского пароля zabbix у Admin — из create.sql.gz образа zabbix-server-pgsql 7.0.
# shellcheck disable=SC2016  # $ в хеше — часть строки, а не переменные
DEFAULT_ADMIN_HASH='$2y$10$92nDno4n0Zm7Ej7Jfsz8WukBfgSS/U0QkIuu8WkJPihXBb2A1UrEK'
password_changed() {
    local h
    h="$(sql "SELECT passwd FROM users WHERE username = 'Admin'")" || return $?
    [[ -n "$h" && "$h" != "$DEFAULT_ADMIN_HASH" ]]
}
problems() {
    local n
    n="$(sql "SELECT count(*) FROM problem WHERE source = 0 AND object = 0 AND r_eventid IS NULL AND name IN ('Очередь orders растёт', 'Очередь emails растёт')")" || return $?
    [[ "$n" == "2" ]]
}

check 0 "веб-интерфейс Zabbix отвечает на 127.0.0.1:8080" web
check 1 "сервер получает agent.ping от агента (zabbix_get)" agent_ping
check 2 "агент отдаёт правило обнаружения app.queues.discovery (UserParameter)" userparam
check 3 "хост web-01 заведён с шаблоном Linux by Zabbix agent" linked
check 4 "на web-01 обнаружены элементы app.queue.len[…] для очередей" discovered
check 5 "пароль Admin сменён (не заводской zabbix)" password_changed
check 6 "открыты проблемы «Очередь orders растёт» и «Очередь emails растёт»" problems
lab_finish
