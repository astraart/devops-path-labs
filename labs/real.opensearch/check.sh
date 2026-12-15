#!/usr/bin/env bash
# Проверка практики «OpenSearch: логи через Fluent Bit, шаблон, ISM и Dashboards» (real.opensearch).
# Только читает: запросы GET к OpenSearch на 127.0.0.1:9200 и к Dashboards на 127.0.0.1:5601,
# пароль admin берётся из ~/lab-opensearch/.env и передаётся curl через stdin, а не в командной строке.
# Запуск: ./labs/real.opensearch/check.sh ЧИСЛО
set -euo pipefail
# shellcheck source=../../lib/common.sh
source "$(dirname "$0")/../../lib/common.sh"
lab_init real.opensearch "$@"

DIR="$H/lab-opensearch"

password() { sed -n 's/^OS_PASSWORD=//p' "$DIR/.env" 2>/dev/null | head -n 1; }
# req URL — GET с паролем admin; тело ответа в stdout.
req() {
    local pw
    pw="$(password)"
    [[ -n "$pw" ]] || return 1
    printf 'user = "admin:%s"\n' "$pw" | curl -fsk -m 10 --config - "$1"
}
os() { req "https://127.0.0.1:9200$1"; }
json() { python3 -I -c "import json, sys; d = json.load(sys.stdin); sys.exit(0 if ($1) else 1)"; }

alive() { os /_cluster/health | json 'd["status"] in ("green", "yellow")'; }
template() {
    os /_index_template/web-logs | json 'any(t["name"] == "web-logs" and "web-logs-*" in t["index_template"]["index_patterns"] and t["index_template"]["template"]["mappings"]["properties"]["level"]["type"] == "keyword" for t in d["index_templates"])'
}
mapping() {
    local out
    out="$(os '/web-logs-*/_mapping')" || return $?
    json 'len(d) > 0 and all(v["mappings"]["properties"].get("level", {}).get("type") == "keyword" for v in d.values())' <<<"$out"
}
no_dups() {
    local lines n
    lines="$(wc -l < "$DIR/logs/app.log" 2>/dev/null)" || return 1
    n="$(os '/web-logs-*/_count' | python3 -I -c 'import json, sys; print(json.load(sys.stdin)["count"])')" || return $?
    (( lines >= 200 && n == lines ))
}
ism() {
    os '/_plugins/_ism/explain/web-logs-*' | json 'd.get("total_managed_indices", 0) > 0 and all(v.get("policy_id") == "web-logs-retention" for k, v in d.items() if k != "total_managed_indices")'
}
pattern() {
    req 'http://127.0.0.1:5601/api/saved_objects/_find?type=index-pattern&per_page=100' | json 'any(o["attributes"]["title"] == "web-logs-*" and o["attributes"].get("timeFieldName") == "@timestamp" for o in d["saved_objects"])'
}

check 0 "OpenSearch отвечает по HTTPS с паролем из ~/lab-opensearch/.env" alive
check 1 "шаблон web-logs для web-logs-*: level — keyword" template
check 2 "в индексах web-logs-* поле level — keyword (шаблон применился)" mapping
check 3 "документов в web-logs-* ровно столько, сколько строк в logs/app.log (не меньше 200)" no_dups
check 4 "к индексам web-logs-* подключена политика ISM web-logs-retention" ism
check 5 "в Dashboards есть index pattern web-logs-* с полем времени @timestamp" pattern
lab_finish
