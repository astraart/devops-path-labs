#!/usr/bin/env bash
# Проверка практики «Keepalived: плавающий IP перед двумя HAProxy» (real.keepalived).
# Только читает: список network namespaces, keepalived -t по конфигурациям, процессы в пространствах lb1 и lb2,
# адреса их интерфейсов, ответ HAProxy на 127.0.0.1:8404/health внутри каждого пространства и журнал оповещений.
# Ничего не запускает и не меняет. Запуск: sudo ./labs/real.keepalived/check.sh ЧИСЛО
set -euo pipefail
# shellcheck source=../../lib/common.sh
source "$(dirname "$0")/../../lib/common.sh"
lab_init real.keepalived "$@"

VIP="10.99.0.100"
CONF="/etc/keepalived"

# Значение параметра из keepalived.conf: первое вхождение ключевого слова, без комментариев.
kv() { sed 's/#.*//' "$2" | awk -v k="$1" '$1 == k { print $2; exit }'; }

namespaces() {
    local out
    out="$(as_root ip netns list)" || return $?
    grep -Eq '^lb1( |$)' <<<"$out" && grep -Eq '^lb2( |$)' <<<"$out"
}
config_test() {
    as_root keepalived -t -f "$CONF/lb1.conf" && as_root keepalived -t -f "$CONF/lb2.conf"
}
same_group() {
    local f1="$CONF/lb1.conf" f2="$CONF/lb2.conf" p1 p2
    [[ -r $f1 && -r $f2 ]] || return "$RC_ROOT"
    [[ "$(kv virtual_router_id "$f1")" == "$(kv virtual_router_id "$f2")" ]] || return 1
    [[ -n "$(kv auth_pass "$f1")" && "$(kv auth_pass "$f1")" == "$(kv auth_pass "$f2")" ]] || return 1
    p1="$(kv priority "$f1")"; p2="$(kv priority "$f2")"
    [[ "$p1" =~ ^[0-9]+$ && "$p2" =~ ^[0-9]+$ && $p1 -gt $p2 ]]
}
tracked() {
    local f
    for f in "$CONF/lb1.conf" "$CONF/lb2.conf"; do
        [[ -r $f ]] || return "$RC_ROOT"
        grep -Eq '^[[:space:]]*vrrp_script[[:space:]]+chk_haproxy' "$f" || return 1
        grep -Eq '^[[:space:]]*script[[:space:]]+"?/etc/keepalived/' "$f" || return 1
        grep -Eq '^[[:space:]]*track_script' "$f" || return 1
    done
}
running() {
    local n pids
    for n in lb1 lb2; do
        pids="$(as_root ip netns pids "$n")" || return $?
        [[ -n "$pids" ]] || return 1
        # shellcheck disable=SC2086
        ps -o comm= -p $pids | grep -qx keepalived || return 1
    done
}
haproxy_ok() {
    local n
    for n in lb1 lb2; do
        as_root ip netns exec "$n" curl -fsS -m 2 -o /dev/null http://127.0.0.1:8404/health || return $?
    done
}
vip_on_lb1() {
    local a1 a2
    a1="$(as_root ip -n lb1 -4 -o addr show dev eth0)" || return $?
    a2="$(as_root ip -n lb2 -4 -o addr show dev eth0)" || return $?
    grep -q " $VIP/" <<<"$a1" && ! grep -q " $VIP/" <<<"$a2"
}
# Журнал создаёт скрипт оповещения от root с правами 600.
failover_seen() {
    local log
    log="$(as_root cat /var/log/keepalived-notify.log)" || return $?
    grep -q 'lb2 INSTANCE VI_1 MASTER' <<<"$log"
}

check 0 "есть пространства имён lb1 и lb2" namespaces
check 1 "keepalived -t принимает конфигурации lb1 и lb2" config_test
check 2 "одна группа VRRP: номер и пароль совпадают, приоритет lb1 выше" same_group
check 3 "у обоих узлов проверка chk_haproxy из /etc/keepalived подключена к VI_1" tracked
check 4 "keepalived работает в обоих пространствах" running
check 5 "HAProxy отвечает на /health в обоих узлах" haproxy_ok
check 6 "VIP $VIP ровно на одном узле — на lb1" vip_on_lb1
check 7 "переезд проверен: в журнале оповещений lb2 был MASTER" failover_seen
lab_finish
