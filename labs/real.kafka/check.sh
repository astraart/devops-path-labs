#!/usr/bin/env bash
# Проверка практики «Kafka: кластер из трёх брокеров, отказ и восстановление» (real.kafka).
# Только читает: docker inspect трёх контейнеров проекта lab-kafka и утилиты Kafka внутри kafka1
# (describe для кворума, топиков, групп и настроек). Ничего не создаёт, не пишет в топики и не сдвигает смещения.
# Прогон 2026-12-18 на apache/kafka:4.3.1: шаги практики дословно — 8/8. Негативные проверки: остановлен kafka3 —
# ✗ 0 и 5; узел вернулся без выборов PREFERRED — ✗ 5; одно непрочитанное сообщение — ✗ 6; снят retention.ms — ✗ 7.
# Запуск: ./labs/real.kafka/check.sh ЧИСЛО
set -euo pipefail
# shellcheck source=../../lib/common.sh
source "$(dirname "$0")/../../lib/common.sh"
lab_init real.kafka "$@"

K1="lab-kafka-kafka1-1"
k() { local tool="$1"; shift; timeout 60 docker exec "$K1" "/opt/kafka/bin/$tool" --bootstrap-server kafka1:9092 "$@" 2>/dev/null; }

running() {
    local c st
    for c in 1 2 3; do
        st="$(docker inspect -f '{{.State.Running}}' "lab-kafka-kafka$c-1" 2>/dev/null)" || return 1
        [[ "$st" == true ]] || return 1
    done
}
quorum() {
    local out
    out="$(k kafka-metadata-quorum.sh describe --status)" || return 1
    grep -qE '^LeaderId:[[:space:]]+[123]$' <<<"$out" &&
        [[ "$(grep '^CurrentVoters:' <<<"$out" | grep -o '"id": [0-9]*' | sort -u | wc -l)" -eq 3 ]]
}
no_autocreate() {
    local out
    out="$(k kafka-configs.sh --describe --all --entity-type brokers --entity-name 1)" || return 1
    grep -qE '^[[:space:]]*auto\.create\.topics\.enable=false ' <<<"$out"
}
orders_topic() {
    local out
    out="$(k kafka-topics.sh --describe --topic orders)" || return 1
    grep -qE 'PartitionCount: 6[[:space:]]+ReplicationFactor: 3[[:space:]]+Configs: .*min\.insync\.replicas=2' <<<"$out"
}
offsets_rf() {
    local out
    out="$(k kafka-topics.sh --describe --topic __consumer_offsets)" || return 1
    grep -qE 'ReplicationFactor: 3' <<<"$out"
}
healthy() {
    local urp out
    urp="$(k kafka-topics.sh --describe --under-replicated-partitions)" || return 1
    [[ -z "$urp" ]] || return 1
    out="$(k kafka-topics.sh --describe --topic orders)" || return 1
    awk '/Partition: / { n++; for (i = 1; i <= NF; i++) { if ($i == "Leader:") l = $(i + 1); if ($i == "Replicas:") { split($(i + 1), r, ","); p = r[1] } } if (l != p) bad++ }
        END { exit !(n == 6 && bad == 0) }' <<<"$out"
}
billing_lag() {
    local out
    out="$(k kafka-consumer-groups.sh --describe --group billing)" || return 1
    awk '$1 == "billing" && $2 == "orders" { n++; if ($6 != "0") bad++ } END { exit !(n == 6 && bad == 0) }' <<<"$out"
}
retention() {
    local out
    out="$(k kafka-configs.sh --describe --entity-type topics --entity-name orders)" || return 1
    grep -qE '^[[:space:]]*retention\.ms=259200000 ' <<<"$out"
}

check 0 "три контейнера lab-kafka запущены" running
check 1 "кворум KRaft: три голосующих узла и лидер" quorum
check 2 "автосоздание топиков выключено (auto.create.topics.enable=false)" no_autocreate
check 3 "топик orders: 6 партиций, RF 3, min.insync.replicas=2" orders_topic
check 4 "__consumer_offsets с RF 3" offsets_rf
check 5 "нет недореплицированных партиций, лидеры orders — предпочтительные" healthy
check 6 "группа billing: смещения по всем 6 партициям orders, lag 0" billing_lag
check 7 "у orders retention.ms=259200000 (3 дня)" retention
lab_finish
