#!/usr/bin/env bash
# Проверка практики «Kyverno: политики, исключения, мутации и генерация» (real.kyverno).
# Только читает: kubectl get по объектам Kyverno, подам, отчётам и NetworkPolicy в текущем контексте kubectl;
# kyverno test по файлам в ~/lab-kyverno/tests (локально, без кластера). Политики, исключения и объекты не создаёт и не меняет.
# Прогон 2026-12-19: Kyverno v1.20.0 (install.yaml из релиза), kyverno CLI v1.20.0, kind 0.33.0 (Kubernetes 1.37.0) —
# шаги практики дословно, 8/8 (на стенде кластер kind создан с обходом cgroup v1 хоста, образы Kyverno и nginx загружены
# в узел через ctr, потому что узел без выхода в интернет; остальное — как в шагах).
# Негативные проверки: reports-controller отмасштабирован в 0 — ✗ 0; --enablePolicyException=false — ✗ 1; политика в Audit —
# ✗ 2; под shop/web удалён — ✗ 3; исключение удалено — ✗ 4; у подов web снята метка team — ✗ 5; у мутации убран autogen —
# ✗ 5; synchronize выключен — ✗ 6; ожидание в kyverno-test.yaml испорчено — ✗ 7; нет доступа к кластеру — ✗ всё, кроме 7.
# Запуск: ./labs/real.kyverno/check.sh ЧИСЛО
set -euo pipefail
# shellcheck source=../../lib/common.sh
source "$(dirname "$0")/../../lib/common.sh"
lab_init real.kyverno "$@"

DIR="$H/lab-kyverno"
kc() { timeout 30 kubectl "$@" 2>/dev/null; }
pyj() { python3 -I -c "import json, sys
d = json.load(sys.stdin)
$1"; }

controllers() {
    kc -n kyverno get deploy -o json | pyj '
names = {"kyverno-admission-controller", "kyverno-background-controller", "kyverno-cleanup-controller", "kyverno-reports-controller"}
ready = {i["metadata"]["name"] for i in d["items"]
         if i["spec"].get("replicas", 1) >= 1 and i.get("status", {}).get("readyReplicas", 0) >= i["spec"].get("replicas", 1)}
sys.exit(0 if names <= ready else 1)'
}
exceptions_on() {
    kc -n kyverno get deploy kyverno-admission-controller -o json | pyj '
a = d["spec"]["template"]["spec"]["containers"][0].get("args", [])
sys.exit(0 if "--enablePolicyException=true" in a and "--exceptionNamespace=kyverno-exceptions" in a else 1)'
}
latest_deny() {
    kc get validatingpolicies.policies.kyverno.io disallow-latest-tag -o json | pyj '
s = d["spec"]
e = " ".join(v.get("expression", "") for v in s.get("validations", []))
sys.exit(0 if s.get("validationActions") == ["Deny"] and "matches(" in e and d.get("status", {}).get("conditionStatus", {}).get("ready") else 1)'
}
report() {
    kc -n shop get policyreports.wgpolicyk8s.io -o json | pyj '
ok = any(i.get("scope", {}).get("name") == "web" and i.get("scope", {}).get("kind") == "Pod"
         and any(r.get("policy") == "disallow-latest-tag" and r.get("result") == "fail" for r in i.get("results", []))
         for i in d["items"])
sys.exit(0 if ok else 1)'
}
privileged() {
    kc get validatingpolicies.policies.kyverno.io disallow-privileged -o json | pyj 'sys.exit(0 if d["spec"].get("validationActions") == ["Deny"] else 1)' || return 1
    kc -n kyverno-exceptions get policyexceptions.policies.kyverno.io -o json | pyj '
ok = any(any(r.get("name") == "disallow-privileged" and r.get("kind") == "ValidatingPolicy" for r in i["spec"].get("policyRefs", []))
         for i in d["items"])
sys.exit(0 if ok else 1)' || return 1
    kc -n shop get pod node-agent -o json | pyj '
sys.exit(0 if any(c.get("securityContext", {}).get("privileged") for c in d["spec"]["containers"]) else 1)' || return 1
    ! kc -n shop get pod intruder >/dev/null
}
mutated() {
    kc get mutatingpolicies.policies.kyverno.io add-team-label -o json | pyj '
c = d["spec"].get("autogen", {}).get("podControllers", {}).get("controllers")
sys.exit(0 if c == [] else 1)' || return 1
    kc -n shop get pods -l app=web -o json | pyj '
p = d["items"]
sys.exit(0 if p and all(i["metadata"].get("labels", {}).get("team") == "shop" for i in p) else 1)'
}
generated() {
    kc get generatingpolicies.policies.kyverno.io default-deny-ingress -o json | pyj '
sys.exit(0 if d["spec"].get("evaluation", {}).get("synchronize", {}).get("enabled") is True else 1)' || return 1
    kc -n team-a get networkpolicy default-deny-ingress -o json | pyj '
l = d["metadata"].get("labels", {})
sys.exit(0 if l.get("generate.kyverno.io/policy-name") == "default-deny-ingress" and d["spec"].get("policyTypes") == ["Ingress"] else 1)'
}
tests() {
    [[ -f "$DIR/tests/kyverno-test.yaml" ]] || return 1
    local out
    out="$(cd "$DIR" && timeout 60 kyverno test tests 2>&1)" || return 1
    grep -q 'Test Summary: [1-9][0-9]* tests passed and 0 tests failed' <<<"$out"
}

check 0 "четыре контроллера Kyverno готовы" controllers
check 1 "исключения включены и разрешены только из kyverno-exceptions" exceptions_on
check 2 "disallow-latest-tag: Deny, выражение с matches, политика готова" latest_deny
check 3 "в отчёте по поду shop/web — нарушение disallow-latest-tag" report
check 4 "privileged запрещён, node-agent пропущен исключением, intruder — нет" privileged
check 5 "поды web получили team=shop, autogen у мутации выключен" mutated
check 6 "в team-a сгенерирована default-deny-ingress, synchronize включён" generated
check 7 "kyverno test по ~/lab-kyverno/tests проходит" tests
lab_finish
