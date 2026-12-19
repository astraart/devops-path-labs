#!/usr/bin/env bash
# Проверка практики «ClickHouse: две реплики, Keeper, отказ и восстановление из бэкапа» (real.clickhouse).
# Только читает: запросы GET к HTTP-интерфейсу ClickHouse на 127.0.0.1:8123 (GET всегда выполняется в режиме readonly),
# к соседней реплике — через clusterAllReplicas. Пароль default берётся из ~/lab-ch/.env и передаётся curl через stdin.
# Прогон 2026-12-19: clickhouse-server и clickhouse-keeper 26.8 (26.8.69.10) в Docker Compose — шаги практики дословно, 8/8,
# проверка 9/9; до шага 7 — ✗ 7, 8.
# Негативные проверки: роли analyst выдан INSERT — ✗ 6; TTL снят (REMOVE TTL) — ✗ 2; падающая мутация — ✗ 5; на ch2
# остановлены fetches и добавлены строки — ✗ 4, 8; Keeper остановлен — ✗ 3; ch2 остановлена — ✗ 1, 3, 4, 5, 6; секрет
# кластера убран из cluster.xml — ✗ 1, 3, 4, 5, 6; неверный пароль в .env — ✗ всё; число строк изменилось после учений — ✗ 8.
# Запуск: ./labs/real.clickhouse/check.sh ЧИСЛО
set -euo pipefail
# shellcheck source=../../lib/common.sh
source "$(dirname "$0")/../../lib/common.sh"
lab_init real.clickhouse "$@"

DIR="$H/lab-ch"

password() { sed -n 's/^CH_PASSWORD=//p' "$DIR/.env" 2>/dev/null | head -n 1; }
# q SQL — один запрос, ответ в формате TSV в stdout.
q() {
    local pw
    pw="$(password)"
    [[ -n "$pw" ]] || return 1
    printf 'user = "default:%s"\n' "$pw" | curl -fsS -m 20 --config - --get --data-urlencode "query=$1" http://127.0.0.1:8123/ 2>/dev/null
}

alive() { [[ "$(q 'SELECT version()')" == 26.8.* ]]; }
replicas_reachable() { [[ "$(q "SELECT count() FROM clusterAllReplicas('shop', system.one)")" == 2 ]]; }
schema() {
    [[ "$(q "SELECT engine, partition_key, sorting_key, position(create_table_query, 'TTL ts + toIntervalDay(90)') > 0 FROM system.tables WHERE database = 'shop' AND name = 'events'")" \
        == $'ReplicatedMergeTree\ttoYYYYMM(ts)\tevent, user_id, ts\t1' ]]
}
healthy() {
    [[ "$(q "SELECT count(), sum(is_readonly), min(active_replicas), max(absolute_delay) FROM clusterAllReplicas('shop', system.replicas) WHERE database = 'shop' AND table = 'events'")" \
        == $'2\t0\t2\t0' ]]
}
same_data() {
    local out
    out="$(q "SELECT count(), countIf(ts < now() - INTERVAL 90 DAY) FROM clusterAllReplicas('shop', shop.events) GROUP BY hostName()")" || return 1
    # две строки «число строк, из них старше 90 дней»: числа равны, не меньше миллиона, старых нет
    awk -F'\t' 'NR == 1 { a = $1 } $1 != a || $1 < 1000000 || $2 != 0 { bad = 1 } END { exit (NR == 2 && !bad) ? 0 : 1 }' <<<"$out"
}
mutations() {
    [[ "$(q "SELECT countIf(NOT is_done) + countIf(latest_fail_reason != '') FROM clusterAllReplicas('shop', system.mutations) WHERE database = 'shop'")" == 0 ]] || return 1
    [[ "$(q "SELECT count() FROM clusterAllReplicas('shop', shop.events) WHERE user_id = 7")" == 0 ]]
}
access() {
    [[ "$(q "SELECT count() FROM clusterAllReplicas('shop', system.role_grants) WHERE user_name = 'report' AND granted_role_name = 'analyst'")" == 2 ]] || return 1
    # у analyst ровно одно право на каждой реплике: SELECT на всю базу shop
    [[ "$(q "SELECT count(), countIf(access_type = 'SELECT' AND database = 'shop' AND table IS NULL) FROM clusterAllReplicas('shop', system.grants) WHERE role_name = 'analyst'")" == $'2\t2' ]] || return 1
    [[ "$(q "SELECT count() FROM clusterAllReplicas('shop', system.settings_profile_elements) WHERE user_name = 'report' AND inherit_profile = 'report_limits'")" == 2 ]] || return 1
    [[ "$(q "SELECT count() FROM clusterAllReplicas('shop', system.settings_profile_elements) WHERE profile_name = 'report_limits' AND setting_name = 'readonly' AND value = '1'")" == 2 ]] || return 1
    [[ "$(q "SELECT count() FROM clusterAllReplicas('shop', system.quotas) WHERE name = 'report_quota' AND has(apply_to_list, 'analyst')")" == 2 ]]
}
backup() { [[ "$(q "SELECT count() FROM system.backup_log WHERE name LIKE '%''shop-1''%' AND status = 'BACKUP_CREATED'")" -ge 1 ]]; }
restored() {
    local before now
    [[ "$(q "SELECT count() FROM system.backup_log WHERE name LIKE '%''shop-1''%' AND status = 'RESTORED'")" -ge 1 ]] || return 1
    before="$(tr -dc '0-9' < "$DIR/count-before.txt" 2>/dev/null)"
    now="$(q 'SELECT count() FROM shop.events')" || return 1
    [[ -n "$before" && "$now" == "$before" ]]
}

check 0 "ClickHouse 26.8 отвечает на 127.0.0.1:8123 с паролем из ~/lab-ch/.env" alive
check 1 "обе реплики кластера shop доступны друг другу (секрет кластера)" replicas_reachable
check 2 "shop.events — ReplicatedMergeTree: партиции toYYYYMM(ts), ключ (event, user_id, ts), TTL 90 дней" schema
check 3 "реплики shop.events здоровы: обе активны, не только для чтения, без отставания" healthy
check 4 "строк на обеих репликах поровну (не меньше миллиона), старше 90 дней — ни одной" same_data
check 5 "мутации выполнены без ошибок, строк user_id = 7 нет" mutations
check 6 "report: роль analyst только с SELECT ON shop.*, профиль report_limits с readonly, квота на роль" access
check 7 "бэкап shop-1 создан (system.backup_log)" backup
check 8 "таблица восстановлена из shop-1, строк столько же, сколько в count-before.txt" restored
lab_finish
