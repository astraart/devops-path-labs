#!/usr/bin/env bash
# Проверка практики «RabbitMQ: кластер, кворумные очереди, DLX и тревога» (real.rabbitmq).
# Только читает: запросы GET к HTTP API RabbitMQ на 127.0.0.1:15672 и файлы в ~/lab-rmq.
# Пароль admin берётся из ~/lab-rmq/.env и передаётся curl через stdin. JSON разбирает python3 — он стоит на шаге 1.
# Прогон 2026-12-22: RabbitMQ 4.4.2 (Erlang 29.2.1), три узла — шаги практики дословно, проверка 7/7. Образ собран на
# стенде из официального Dockerfile docker-library: Docker Hub ограничил загрузку.
# Негативные проверки: политика без DLX — ✗ 2; app выданы полные права — ✗ 3; добавлен guest — ✗ 4; definitions.json
# с правами 644 — ✗ 6; по два участника у очередей (shrink) — ✗ 1; тревога по памяти — ✗ 0; orders.dead пуста — ✗ 5;
# rmq3 остановлен — ✗ 0, 1; неверный пароль в .env — ✗ 0–5.
# Запуск: ./labs/real.rabbitmq/check.sh ЧИСЛО
set -euo pipefail
# shellcheck source=../../lib/common.sh
source "$(dirname "$0")/../../lib/common.sh"
lab_init real.rabbitmq "$@"

DIR="$H/lab-rmq"

api() {
    local pw
    pw="$(sed -n 's/^RMQ_PASSWORD=//p' "$DIR/.env" 2>/dev/null | head -n 1)"
    [[ -n "$pw" ]] || return 1
    printf 'user = "admin:%s"\n' "$pw" | curl -fsS -m 10 --config - "http://127.0.0.1:15672/api/$1" 2>/dev/null
}
# holds ПУТЬ 'ВЫРАЖЕНИЕ' — ответ API (переменная d) удовлетворяет выражению Python
holds() {
    local out
    out="$(api "$1")" || return 1
    python3 -I -c 'import json, sys
d = json.load(sys.stdin)
sys.exit(0 if eval(sys.argv[1], {"d": d}) else 1)' "$2" <<<"$out"
}

nodes() {
    # health/checks/alarms отвечает сразу, а mem_alarm в /api/nodes отстаёт на 10–15 секунд
    holds nodes 'len(d) == 3 and all(n["running"] for n in d)' &&
        holds overview 'd["rabbitmq_version"].startswith("4.4.")' &&
        holds health/checks/alarms 'd["status"] == "ok"'
}
quorum_queue() {
    holds "queues/shop/$1" 'd["type"] == "quorum" and len(d["members"]) == 3 and len(d["online"]) == 3'
}
queues() {
    # статистика в HTTP API обновляется с задержкой в несколько секунд: сразу после grow нужен повтор
    local try
    for try in 1 2 3; do
        if quorum_queue orders.new && quorum_queue orders.dead; then return 0; fi
        [[ $try == 3 ]] || sleep 4
    done
    return 1
}
policy() {
    holds policies/shop/orders 'd["definition"].get("dead-letter-exchange") == "orders.dlx" and d["definition"].get("dead-letter-strategy") == "at-least-once" and d["definition"].get("overflow") == "reject-publish" and d["definition"].get("delivery-limit") == 5' &&
        holds queues/shop/orders.new 'd.get("policy") == "orders"' &&
        holds exchanges/shop/orders.dlx/bindings/source 'any(b["destination"] == "orders.dead" for b in d)'
}
permissions() {
    holds permissions/shop/app 'd["configure"] == "" and d["write"] == "^orders$" and d["read"] == r"^orders\."'
}
users() { holds users 'not any(u["name"] == "guest" for u in d) and any(u["name"] == "app" and not u["tags"] for u in d)'; }
drained() {
    holds queues/shop/orders.new 'd["messages"] == 0' && holds queues/shop/orders.dead 'd["messages"] >= 1'
}
definitions() {
    local f="$DIR/definitions.json"
    [[ "$(stat -c %a "$f")" == 600 ]] || return 1
    python3 -I -c 'import json, sys
d = json.load(open(sys.argv[1]))
q = {x["name"] for x in d["queues"]}
sys.exit(0 if {"orders.new", "orders.dead"} <= q and any(p["name"] == "orders" for p in d["policies"]) else 1)' "$f"
}

check 0 "три узла RabbitMQ 4.4 работают, тревог нет" nodes
check 1 "orders.new и orders.dead — кворумные, по три участника на связи" queues
check 2 "политика orders: DLX, at-least-once, reject-publish, пять неудачных доставок" policy
check 3 "app: без configure, write только в orders, read только из orders.*" permissions
check 4 "guest удалён, у app нет тегов" users
check 5 "orders.new разобрана, битый заказ лежит в orders.dead" drained
check 6 "definitions.json с правами 600, внутри очереди и политика" definitions
lab_finish
