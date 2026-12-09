#!/usr/bin/env bash
# Проверка практики «Кластер Patroni из трёх узлов с etcd и HAProxy» (real.patroni).
# Только читает: REST API Patroni (127.0.0.1:8008–8010), здоровье etcd и статистику HAProxy на localhost.
# Запуск: ./labs/real.patroni/check.sh ЧИСЛО
set -euo pipefail
# shellcheck source=../../lib/common.sh
source "$(dirname "$0")/../../lib/common.sh"
lab_init real.patroni "$@"

# Ответ REST API любого живого узла: лидер мог смениться, а узел — упасть.
api() {
    local p out
    for p in 8008 8009 8010; do
        if out="$(curl -fsS -m 3 "http://127.0.0.1:$p/$1")"; then echo "$out"; return 0; fi
    done
    return 1
}
count() { grep -o "$1" <<<"$2" | wc -l; }
# Серверы раздела HAProxy в состоянии UP (статистика в CSV: 1-е поле — раздел, 2-е — сервер, 18-е — статус).
up_in() {
    local csv
    csv="$(curl -fsS -m 3 'http://127.0.0.1:7000/;csv')" || return 1
    awk -F, -v s="$1" '$1 == s && $2 != "FRONTEND" && $2 != "BACKEND" && $18 == "UP"' <<<"$csv" | wc -l
}

etcd_ok() { local out; out="$(curl -fsS -m 3 http://127.0.0.1:2379/health)"; grep -q '"health": *"true"' <<<"$out"; }
members() {
    local out
    out="$(api cluster)" || return 1
    [[ "$(count '"api_url"' "$out")" -eq 3 && "$(count '"role": *"leader"' "$out")" -eq 1 ]]
}
streaming() { local out; out="$(api cluster)" || return 1; [[ "$(count '"state": *"streaming"' "$out")" -eq 2 ]]; }
haproxy_ok() { local p r; p="$(up_in primary)" && r="$(up_in replicas)" || return 1; [[ "$p" -eq 1 && "$r" -eq 2 ]]; }
# История смен лидера: [[1, LSN, причина, время, лидер], [2, …]] — по записи на каждую смену.
switched() { local out; out="$(api history)" || return 1; [[ "$(count '\[[0-9]' "$out")" -ge 2 ]]; }

check 0 "etcd здоров (127.0.0.1:2379/health)" etcd_ok
check 1 "в кластере три узла и ровно один лидер" members
check 2 "обе реплики в состоянии streaming" streaming
check 3 "HAProxy: в primary один сервер UP, в replicas — два" haproxy_ok
check 4 "в истории кластера не меньше двух смен лидера: switchover и авария" switched
lab_finish
