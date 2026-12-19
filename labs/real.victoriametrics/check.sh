#!/usr/bin/env bash
# Проверка практики «VictoriaMetrics: vmagent, vmalert, отказ базы и бэкап» (real.victoriametrics).
# Только читает: docker inspect контейнеров lab-vm-*, GET-запросы к VictoriaMetrics (127.0.0.1:8428), vmagent (127.0.0.1:8429)
# и vmalert (127.0.0.1:8880), файлы в ~/lab-vm. Ничего не записывает в базу, не перезагружает конфиги и не трогает бэкап.
# Прогон 2026-12-19: victoria-metrics, vmagent, vmalert, vmbackup, vmrestore v1.158.0, node_exporter 1.13.1, Alertmanager 0.35.1 —
# шаги практики дословно, 9/9 (от root; vmbackup с --user отдельно проверен от uid 1000 — бэкап завершён, файлы его).
# Негативные проверки: vmalert остановлен — ✗ 0, 3; VictoriaMetrics остановлена на минуту — ✗ 5 (первые ~40 с vmagent держит
# данные в памяти) и остальные запросы к базе; -retentionPeriod=30d — ✗ 1; из scrape.yml убран relabeling — ✗ 6;
# нет backup_complete.ignore — ✗ 7; ряд shop_orders_total удалён — ✗ 8.
# Запуск: ./labs/real.victoriametrics/check.sh ЧИСЛО
set -euo pipefail
# shellcheck source=../../lib/common.sh
source "$(dirname "$0")/../../lib/common.sh"
lab_init real.victoriametrics "$@"

DIR="$H/lab-vm"
VM=127.0.0.1:8428
AGENT=127.0.0.1:8429
ALERT=127.0.0.1:8880
get() { curl -fsS --max-time 10 "$@" 2>/dev/null; }
q() { get "$VM/api/v1/query" --data-urlencode "query=$1"; }
pyj() { python3 -I -c "import json, sys
d = json.load(sys.stdin)
$1"; }
metric() { get "$AGENT/metrics" | awk -v m="$1" '$1 ~ "^"m"(\\{|$)" {s += $NF; n++} END {if (n) print s; else exit 1}'; }

running() {
    local c st
    for c in victoriametrics node-exporter vmagent alertmanager vmalert; do
        st="$(docker inspect -f '{{.State.Status}}' "lab-vm-$c-1" 2>/dev/null)" || return 1
        [[ "$st" == running ]] || return 1
    done
}
retention() { get "$VM/flags" | grep -qx -- '-retentionPeriod="90d"'; }
targets() {
    get "$AGENT/api/v1/targets" | pyj '
t = d["data"]["activeTargets"]
jobs = {x["labels"].get("job") for x in t if x["health"] == "up"}
sys.exit(0 if {"node", "vmagent"} <= jobs and all(x["health"] == "up" for x in t) else 1)'
}
rules() {
    get "$ALERT/api/v1/rules" | pyj '
r = {x["name"]: x for g in d["data"]["groups"] for x in g["rules"]}
ok = all(n in r and r[n].get("health") == "ok" for n in ("TargetDown", "instance:node_cpu:rate5m"))
sys.exit(0 if ok and r["TargetDown"]["type"] == "alerting" and r["instance:node_cpu:rate5m"]["type"] == "recording" else 1)'
}
recorded() { q 'instance:node_cpu:rate5m' | pyj 'sys.exit(0 if d["status"] == "success" and d["data"]["result"] else 1)'; }
queue() {
    local p dr
    p="$(metric vmagent_remotewrite_pending_data_bytes)" || return 1
    dr="$(metric vmagent_remotewrite_packets_dropped_total)" || return 1
    [[ "$p" == 0 && "$dr" == 0 ]]
}
relabel() {
    [[ "$(metric vm_promscrape_config_last_reload_successful)" == 1 ]] || return 1
    grep -q 'metric_relabel_configs' "$DIR/scrape.yml" 2>/dev/null || return 1
    q 'count({job="node",__name__=~"go_.*"})' | pyj 'sys.exit(0 if d["status"] == "success" and not d["data"]["result"] else 1)' || return 1
    q 'count({job="node"})' | pyj 'sys.exit(0 if d["data"]["result"] else 1)'
}
backup() { [[ -f "$DIR/backup/daily/backup_complete.ignore" ]]; }
restored() {
    q 'last_over_time(shop_orders_total{shop="msk"}[1d])' | pyj '
r = d["data"]["result"]
sys.exit(0 if len(r) == 1 and r[0]["value"][1] == "42" else 1)'
}

check 0 "пять контейнеров lab-vm запущены" running
check 1 "срок хранения — 90d" retention
check 2 "vmagent: цели node и vmagent в состоянии up" targets
check 3 "vmalert: правило записи и алерт TargetDown загружены" rules
check 4 "ряд recording-правила есть в базе" recorded
check 5 "очередь vmagent пуста, потерь нет" queue
check 6 "метрики go_* у node отрезаны relabeling, конфиг применён" relabel
check 7 "бэкап vmbackup в ~/lab-vm/backup/daily завершён" backup
check 8 "ряд shop_orders_total{shop=\"msk\"} = 42 восстановлен" restored
lab_finish
