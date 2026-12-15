#!/usr/bin/env bash
# Проверка практики «OpenTelemetry: трейсы двух сервисов через Collector в Jaeger» (real.otel).
# Только читает: ~/lab-otel/collector.yaml и front.log, health_check (127.0.0.1:13133) и метрики (127.0.0.1:8888)
# Collector, API v3 Jaeger на 127.0.0.1:16686. Ничего не отправляет в Collector и не запускает.
# Запуск: ./labs/real.otel/check.sh ЧИСЛО
set -euo pipefail
# shellcheck source=../../lib/common.sh
source "$(dirname "$0")/../../lib/common.sh"
lab_init real.otel "$@"

DIR="$H/lab-otel"
J=http://127.0.0.1:16686/api/v3

metrics() { curl -s -m 5 http://127.0.0.1:8888/metrics; }
metric() { metrics | awk -v p="$1" 'index($0, p) == 1 { s += $NF } END { print s + 0 }'; }
# spans ФИЛЬТР — читает трейс API v3 из stdin; ФИЛЬТР — выражение Python над списком (сервис, имя, код статуса).
spans() {
    python3 -I -c '
import json, sys
sp = [({a["key"]: a["value"].get("stringValue") for a in r["resource"]["attributes"]}.get("service.name"), s["name"], s.get("status", {}).get("code", 0), s.get("attributes", []))
      for r in json.load(sys.stdin)["result"]["resourceSpans"] for ss in r["scopeSpans"] for s in ss["spans"]]
sys.exit(0 if (eval(sys.argv[1])) else 1)
' "$1"
}

healthy() { curl -s -m 5 http://127.0.0.1:13133/ | grep -q '"status":"Server available"'; }
config() {
    local f="$DIR/collector.yaml"
    grep -qE '^\s*processors: \[memory_limiter[],]' "$f" &&
        ! grep -qE '^  batch:|^\s*-\s*batch\s*$|processors:.*[[ ,]batch[],]' "$f" &&
        grep -qE '^\s*otlp_grpc(/[a-z0-9_]+)?:\s*$' "$f"
}
services() { curl -s -m 5 "$J/services" | python3 -I -c 'import json, sys; s = json.load(sys.stdin)["services"]; sys.exit(0 if {"front", "back"} <= set(s) else 1)'; }
error_trace() {
    local tid
    tid="$(grep 'buy fail' "$DIR/front.log" 2>/dev/null | tail -n 1 | grep -o 'trace_id=[0-9a-f]\{32\}' | cut -d= -f2)"
    [[ -n "$tid" ]] || return 1
    curl -sf -m 5 "$J/traces/$tid" | spans '{"front", "back"} <= {s[0] for s in sp} and any(s[2] == 2 for s in sp)'
}
sampling() {
    (($(metric 'otelcol_processor_tail_sampling_global_count_traces_sampled{decision="sampled"') > 0)) &&
        (($(metric 'otelcol_processor_tail_sampling_global_count_traces_sampled{decision="not_sampled"') > 0))
}
exported() {
    (($(metric 'otelcol_exporter_sent_spans{exporter="otlp_grpc/') > 0)) &&
        (($(metric 'otelcol_exporter_send_failed_spans{exporter="otlp_grpc/') == 0))
}
scrubbed() {
    local now start
    now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    start="$(date -u -d '-1 day' +%Y-%m-%dT%H:%M:%SZ)"
    curl -sf -m 10 "$J/traces?query.service_name=curl-test&query.start_time_min=$start&query.start_time_max=$now" | spans '
len(sp) > 0 and all(
    not any(a["key"] == "http.request.header.authorization" for a in s[3])
    and any(a["key"] == "user.email" and len(a["value"].get("stringValue", "")) == 64
            and all(c in "0123456789abcdef" for c in a["value"]["stringValue"]) for a in s[3])
    for s in sp)'
}

check 0 "Collector жив: health_check на 127.0.0.1:13133" healthy
check 1 "в collector.yaml memory_limiter первым, процессора batch нет, экспортёр otlp_grpc" config
check 2 "в Jaeger есть сервисы front и back" services
check 3 "трейс ошибки из front.log в Jaeger: спаны front и back, есть статус ERROR" error_trace
check 4 "tail sampling работает: часть трейсов сохранена, часть отброшена" sampling
check 5 "экспортёр otlp_grpc отправил спаны без ошибок" exported
check 6 "у спанов curl-test нет заголовка authorization, а user.email захэширован" scrubbed
lab_finish
