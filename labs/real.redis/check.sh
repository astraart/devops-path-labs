#!/usr/bin/env bash
# Проверка практики «Redis: реплики, Sentinel, потеря записей и бэкап» (real.redis).
# Только читает: PING, INFO, CONFIG GET и SENTINEL … через docker compose exec, redis-check-rdb для бэкапа, файлы в ~/lab-redis.
# Пароль Redis контейнеры берут из своего окружения (REDISCLI_AUTH), в аргументах его нет.
# Прогон 2026-12-22: образ redis:8.12 (Redis 8.12.1), три узла и три Sentinel — шаги практики дословно, проверка 7/7.
# Негативные проверки: остановлен sentinel3 — ✗ 2; AOF выключен на реплике — ✗ 4; min-replicas-to-write 0 на мастере — ✗ 5;
# другое число в restored.txt — ✗ 6; обрезан backup/shop.rdb — ✗ 6; реплика остановлена — ✗ 0, 1, 4, 5;
# второй мастер (REPLICAOF NO ONE) — ✗ 1.
# Запуск: ./labs/real.redis/check.sh ЧИСЛО
set -euo pipefail
# shellcheck source=../../lib/common.sh
source "$(dirname "$0")/../../lib/common.sh"
lab_init real.redis "$@"

DIR="$H/lab-redis"
cd "$DIR" 2>/dev/null || true

r() { timeout 10 docker compose exec -T "redis$1" redis-cli "${@:2}" </dev/null 2>/dev/null | tr -d '\r'; }
s() { timeout 10 docker compose exec -T "sentinel$1" env -u REDISCLI_AUTH redis-cli -p 26379 "${@:2}" </dev/null 2>/dev/null | tr -d '\r'; }
# field ИМЯ — значение поля из вывода INFO
field() { sed -n "s/^$1://p"; }
master_ip() { s "$1" SENTINEL GET-MASTER-ADDR-BY-NAME shop | head -n 1; }

alive() {
    local n
    for n in 1 2 3; do
        [[ "$(r "$n" INFO server | field redis_version)" == 8.12.* ]] || return 1
        timeout 10 docker compose exec -T "redis$n" env -u REDISCLI_AUTH redis-cli PING </dev/null 2>/dev/null | grep -q '^NOAUTH' || return 1
    done
}
replication() {
    local n role masters=0 info
    for n in 1 2 3; do
        info="$(r "$n" INFO replication)"
        role="$(field role <<<"$info")"
        if [[ "$role" == master ]]; then
            masters=$((masters + 1))
            [[ "$(grep -c 'state=online' <<<"$info")" == 2 ]] || return 1
        else
            [[ "$role" == slave && "$(field master_link_status <<<"$info")" == up ]] || return 1
        fi
    done
    [[ $masters == 1 ]]
}
sentinels() {
    local n ip
    ip="$(master_ip 1)"
    [[ "$ip" == 10.77.0.1[123] ]] || return 1
    for n in 1 2 3; do
        s "$n" SENTINEL CKQUORUM shop | grep -q '^OK 3 usable Sentinels' || return 1
        [[ "$(master_ip "$n")" == "$ip" ]] || return 1
    done
    # Sentinel и сам узел согласны, кто мастер
    [[ "$(r "${ip##*.1}" INFO replication | field role)" == master ]]
}
failovers() {
    local epoch
    epoch="$(s 1 SENTINEL MASTER shop | grep -A 1 '^config-epoch$' | tail -n 1)"
    [[ "$epoch" =~ ^[0-9]+$ && "$epoch" -ge 3 ]]
}
aof() {
    local n info
    for n in 1 2 3; do
        info="$(r "$n" INFO persistence)"
        [[ "$(field aof_enabled <<<"$info")" == 1 && "$(field aof_last_write_status <<<"$info")" == ok ]] || return 1
    done
}
min_replicas() {
    local n
    for n in 1 2 3; do
        [[ "$(r "$n" CONFIG GET min-replicas-to-write | tail -n 1)" == 1 ]] || return 1
        [[ "$(sed -n 's/^min-replicas-to-write //p' "$DIR/redis$n/redis.conf" | tail -n 1)" == 1 ]] || return 1
    done
}
backup() {
    local before restored keys
    before="$(tr -dc '0-9' < "$DIR/count-before.txt")"
    restored="$(tr -dc '0-9' < "$DIR/restored.txt")"
    keys="$(timeout 20 docker compose exec -T redis1 redis-check-rdb /backup/shop.rdb </dev/null 2>/dev/null | sed -n 's/^\[info\] \([0-9]*\) keys read.*/\1/p')"
    [[ -n "$keys" && "$keys" -ge 1000 && "$before" == "$keys" && "$restored" == "$keys" ]]
}

check 0 "три узла Redis 8.12 отвечают, без пароля — NOAUTH" alive
check 1 "один мастер, две реплики в состоянии online" replication
check 2 "три Sentinel согласны, кто мастер; CKQUORUM — OK" sentinels
check 3 "переключений мастера было не меньше трёх (config-epoch)" failovers
check 4 "AOF включён и пишется на всех узлах" aof
check 5 "min-replicas-to-write 1 — действует и записан в redis.conf на всех узлах" min_replicas
check 6 "бэкап backup/shop.rdb цел, восстановлено столько же ключей" backup
lab_finish
