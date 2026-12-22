#!/usr/bin/env bash
# Проверка практики «Cilium» (real.cilium).
# Только читает: kubectl get по агенту, политикам и подам в текущем контексте kubectl, cilium-dbg endpoint get в агенте,
# запросы curl из подов front и batch к api и двум контейнерам стенда, файлы audit.txt и restart.txt в ~/lab-cilium.
# Прогон 2026-12-22: Cilium 1.20.6, cilium-cli 0.20.3, hubble 1.20.6, kind 0.33.0 (Kubernetes 1.37.0) — шаги практики
# дословно, 8/8. Отличия стенда: кластер kind создан с обходом cgroup v1 хоста, у агента убрана возможность SYS_RESOURCE
# (её нет в песочнице), образы загружены в узлы через ctr, чарт 1.20.6 взят из репозитория cilium/charts, а не с helm.cilium.io.
# Негативные проверки: hubble-relay отмасштабирован в 0 — ✗ 0; ошибка в регулярном выражении — ✗ 1; применена api-plain —
# ✗ 2 и 5; добавлена политика для batch — ✗ 3; у front включён аудит — ✗ 4 и 5; нет restart.txt — ✗ 6; нет доступа
# к кластеру — ✗ всё, кроме 6.
# Запуск: ./labs/real.cilium/check.sh ЧИСЛО
set -euo pipefail
# shellcheck source=../../lib/common.sh
source "$(dirname "$0")/../../lib/common.sh"
lab_init real.cilium "$@"

DIR="$H/lab-cilium"
kc() { timeout 30 kubectl "$@" 2>/dev/null; }
pyj() { python3 -I -c "import json, sys
d = json.load(sys.stdin)
$1"; }
# answer ПОД МЕТОД АДРЕС — код ответа; 000, если соединения нет. Сам под должен работать, иначе проверка не засчитывается.
answer() {
    kc -n shop exec "$1" -- true || { echo "нет пода"; return; }
    kc -n shop exec "$1" -- curl -s -o /dev/null -w '%{http_code}' --max-time 3 -X "$2" "http://$3" || true
}

installed() {
    kc -n kube-system get ds cilium -o json | pyj '
s = d["status"]
sys.exit(0 if s.get("desiredNumberScheduled", 0) >= 2 and s.get("numberReady") == s["desiredNumberScheduled"] else 1)' || return 1
    kc -n kube-system get deploy cilium-operator hubble-relay -o json | pyj '
sys.exit(0 if len(d["items"]) == 2 and all(i.get("status", {}).get("readyReplicas", 0) >= 1 for i in d["items"]) else 1)' || return 1
    kc -n kube-system get ds -o json | pyj 'sys.exit(1 if any(i["metadata"]["name"] == "kube-proxy" for i in d["items"]) else 0)'
}
valid() {
    kc -n shop get cnp -o json | pyj '
ok = {i["metadata"]["name"] for i in d["items"]
      if any(c.get("type") == "Valid" and c.get("status") == "True" for c in i.get("status", {}).get("conditions", []))}
sys.exit(0 if {"api-ingress", "front-egress"} <= ok else 1)'
}
l7() { [[ "$(answer front GET api/orders)" == 200 && "$(answer front GET api/admin)" == 403 ]]; }
stranger() { [[ "$(answer batch GET api/orders)" == 000 ]]; }
egress() { [[ "$(answer front GET partner.lab)" == 200 && "$(answer front GET tracker.lab)" == 000 ]]; }
enforced() {
    kc -n shop get networkpolicy -o json | pyj 'sys.exit(1 if d["items"] else 0)' || return 1
    local id node agent
    id="$(kc -n shop get cep front -o jsonpath='{.status.id}')" || return 1
    node="$(kc -n shop get pod front -o jsonpath='{.spec.nodeName}')" || return 1
    agent="$(kc -n kube-system get pod -l k8s-app=cilium --field-selector "spec.nodeName=$node" -o name)" || return 1
    [[ -n "$id" && -n "$agent" ]] || return 1
    kc -n kube-system exec "$agent" -c cilium-agent -- cilium-dbg endpoint get "$id" -o json | pyj '
sys.exit(0 if d[0]["spec"]["options"].get("PolicyAuditMode") == "Disabled" else 1)'
}
records() {
    grep -q AUDITED "$DIR/audit.txt" || return 1
    grep -qE 'L4 [0-9]+, L7 [0-9]+' "$DIR/restart.txt"
}

check 0 "Cilium, Operator и Hubble Relay готовы, kube-proxy в кластере нет" installed
check 1 "политики api-ingress и front-egress действительны" valid
check 2 "front: GET /orders — 200, GET /admin — 403" l7
check 3 "batch до api не доходит" stranger
check 4 "front: partner.lab доступен, tracker.lab — нет" egress
check 5 "обычных NetworkPolicy нет, аудит у front выключен" enforced
check 6 "в audit.txt есть AUDITED, в restart.txt — число ошибок" records
lab_finish
