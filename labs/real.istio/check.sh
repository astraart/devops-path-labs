#!/usr/bin/env bash
# Проверка практики «Istio: mTLS, канареечный выпуск, доступ и вход через Gateway API» (real.istio).
# Только читает: kubectl get по объектам Istio, Gateway API и подам в текущем контексте kubectl; istioctl analyze;
# запросы GET через kubectl exec из уже созданных подов (client, intruder, клиент в legacy) к сервису echo внутри кластера.
# Ничего не создаёт и не меняет.
# Прогон 2026-12-19: istioctl и istiod 1.32.2 (профиль minimal), kind 0.33.0 с Kubernetes 1.37.0, Gateway API v1.6.1 —
# шаги практики дословно, 8/8 (на стенде кластер kind создавался с --config, образы загружены в узел через ctr — у узла
# нет выхода в интернет), проверка 9/9; после шага 4 — ✗ 3–7. После применения AuthorizationPolicy POST от client ещё
# ~26 с получал 200 по старым соединениям — отсюда sleep 60 в шаге 7.
# Негативные проверки: PeerAuthentication PERMISSIVE — ✗ 2; оставлен VirtualService с abort — ✗ 3, 4; веса 50/50 — ✗ 3;
# нет Telemetry — ✗ 5; в политике нет принципала шлюза — ✗ 6; разрешён POST — ✗ 6; политики нет — ✗ 6; применён
# VirtualService с подмножеством v3 — ✗ 3, 4, 8; снята метка istio-injection — ✗ 1; у Gateway убрана аннотация
# ClusterIP — ✗ 7; echo-v2 масштабирован в 0 — ✗ 4, 6, 8; кластера нет — ✗ всё.
# Запуск: ./labs/real.istio/check.sh ЧИСЛО
set -euo pipefail
# shellcheck source=../../lib/common.sh
source "$(dirname "$0")/../../lib/common.sh"
lab_init real.istio "$@"

kc() { timeout 30 kubectl "$@" 2>/dev/null; }
pyj() { python3 -I -c "import json, sys
d = json.load(sys.stdin)
$1"; }
# from ПОД КОНТЕЙНЕР [аргументы curl] — запрос к echo из пода в shop; ответ в stdout.
from_shop() { local target="$1" c="$2"; shift 2; kc -n shop exec "$target" -c "$c" -- curl -s -m 5 "$@" http://echo; }

istiod() {
    kc -n istio-system get deploy istiod -o json | pyj '
img = d["spec"]["template"]["spec"]["containers"][0]["image"]
ok = img.endswith(":1.32.2") and d.get("status", {}).get("readyReplicas", 0) >= 1
sys.exit(0 if ok else 1)'
}
injected() {
    kc get namespace shop -o json | pyj 'sys.exit(0 if d["metadata"].get("labels", {}).get("istio-injection") == "enabled" else 1)' || return 1
    kc -n shop get pods -o json | pyj '
pods = [p for p in d["items"] if p["metadata"].get("deletionTimestamp") is None]
def meshed(p):
    names = [c["name"] for c in p["spec"].get("initContainers", []) + p["spec"]["containers"]]
    st = p.get("status", {}).get("containerStatuses", []) + [s for s in p.get("status", {}).get("initContainerStatuses", []) if s["name"] == "istio-proxy"]
    return "istio-proxy" in names and st and all(s.get("ready") for s in st)
apps = {p["metadata"].get("labels", {}).get("app") for p in pods}
sys.exit(0 if {"echo", "client"} <= apps and all(meshed(p) for p in pods) else 1)'
}
strict() {
    kc -n shop get peerauthentication default -o json | pyj 'sys.exit(0 if d["spec"].get("mtls", {}).get("mode") == "STRICT" else 1)' || return 1
    # клиент без сайдкара из legacy должен получить отказ
    kc -n legacy get deploy client >/dev/null || return 1
    ! kc -n legacy exec deploy/client -- curl -s -m 5 -o /dev/null http://echo.shop
}
canary() {
    kc -n shop get destinationrule echo -o json | pyj '
s = {x["name"]: x.get("labels", {}).get("version") for x in d["spec"].get("subsets", [])}
sys.exit(0 if s.get("v1") == "v1" and s.get("v2") == "v2" else 1)' || return 1
    kc -n shop get virtualservice echo -o json | pyj '
http = d["spec"].get("http", [])
def dests(r): return {x["destination"].get("subset"): x.get("weight") for x in r.get("route", [])}
first = http[0] if http else {}
hdr = (first.get("match") or [{}])[0].get("headers", {}).get("x-canary", {}).get("exact")
rest = [r for r in http if "match" not in r]
ok = hdr == "yes" and list(dests(first)) == ["v2"] and rest and dests(rest[-1]) == {"v1": 90, "v2": 10} and "fault" not in json.dumps(http)
sys.exit(0 if ok else 1)'
}
canary_header() {
    local out
    for _ in 1 2 3; do
        out="$(from_shop deploy/client curl -H 'x-canary: yes')" || return 1
        [[ "$out" == v2 ]] || return 1
    done
}
access_log() {
    kc -n istio-system get telemetry mesh-default -o json | pyj '
ok = any(p.get("name") == "envoy" for a in d["spec"].get("accessLogging", []) for p in a.get("providers", []))
sys.exit(0 if ok else 1)'
}
authz() {
    kc -n shop get authorizationpolicy echo-allow -o json | pyj '
s = d["spec"]
pr = [p for r in s.get("rules", []) for f in r.get("from", []) for p in f.get("source", {}).get("principals", [])]
methods = [o.get("operation", {}).get("methods") for r in s.get("rules", []) for o in r.get("to", [])]
ok = (s.get("selector", {}).get("matchLabels", {}).get("app") == "echo" and s.get("action", "ALLOW") == "ALLOW"
      and {"cluster.local/ns/shop/sa/client", "cluster.local/ns/shop/sa/shop-gw-istio"} <= set(pr)
      and not any(p == "*" or p.endswith("/*") for p in pr) and methods and all(m == ["GET"] for m in methods))
sys.exit(0 if ok else 1)' || return 1
    [[ "$(from_shop intruder intruder -o /dev/null -w '%{http_code}')" == 403 ]] || return 1
    [[ "$(from_shop deploy/client curl -o /dev/null -w '%{http_code}' -X POST)" == 403 ]] || return 1
    [[ "$(from_shop deploy/client curl -o /dev/null -w '%{http_code}')" == 200 ]]
}
gateway() {
    kc -n shop get gateway shop-gw -o json | pyj '
c = {x["type"]: x["status"] for x in d.get("status", {}).get("conditions", [])}
sys.exit(0 if d["spec"].get("gatewayClassName") == "istio" and c.get("Programmed") == "True" else 1)' || return 1
    kc -n shop get httproute echo -o json | pyj '
b = {x["name"]: x.get("weight", 1) for r in d["spec"].get("rules", []) for x in r.get("backendRefs", [])}
acc = any(c["type"] == "Accepted" and c["status"] == "True" for p in d.get("status", {}).get("parents", []) for c in p.get("conditions", []))
sys.exit(0 if b == {"echo-v1": 90, "echo-v2": 10} and acc else 1)'
}
analyze() { timeout 60 istioctl analyze -n shop >/dev/null 2>&1; }

check 0 "istiod 1.32.2 работает" istiod
check 1 "namespace shop с istio-injection=enabled, во всех подах istio-proxy, все готовы" injected
check 2 "mTLS STRICT в shop: клиент без сайдкара из legacy получает отказ" strict
check 3 "канарейка: подмножества v1 и v2, x-canary: yes → v2 первым правилом, остальное 90/10, без внесённых сбоев" canary
check 4 "запросы с x-canary: yes из client приходят на v2" canary_header
check 5 "журнал доступа включён: Telemetry mesh-default с провайдером envoy" access_log
check 6 "echo-allow: только GET от client и шлюза; intruder и POST — 403, GET от client — 200" authz
check 7 "Gateway shop-gw Programmed, HTTPRoute echo 90/10 на echo-v1 и echo-v2" gateway
check 8 "istioctl analyze -n shop без ошибок" analyze
lab_finish
