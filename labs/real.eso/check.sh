#!/usr/bin/env bash
# Проверка практики «External Secrets» (real.eso).
# Только читает: kubectl get и auth can-i в текущем контексте kubectl, bao status в поде, переменную и файл в поде api
# (сравнивает хеши, значения не печатает), файлы в ~/lab-eso. Манифесты ищет только на текущий пароль из Secret db.
# Прогон 2026-12-22: External Secrets 3.0.0 (чарт из релиза GitHub), OpenBao 2.7.4, Helm 4.3.3, kind 0.33.0 (Kubernetes 1.37.0) —
# шаги практики дословно, 8/8; в шаге 5 после прогона исправлено ожидание файла, исправленные команды выполнены на том же
# стенде. Отличия стенда: кластер kind создан с обходом cgroup v1 хоста, образы загружены в узел через ctr.
# Негативные проверки: webhook отмасштабирован в 0 — ✗ 0; хранилище запечатано — ✗ 1; вход по токену — ✗ 2; лишний ключ
# в Secret — ✗ 3; before.txt равен after.txt — ✗ 4; нет denied.txt — ✗ 5; у dev роль cluster-admin — ✗ 6; пароль в yaml или
# права 644 у init.txt — ✗ 7; нет доступа к кластеру — ✗ всё, кроме 5.
# Запуск: ./labs/real.eso/check.sh ЧИСЛО
set -euo pipefail
# shellcheck source=../../lib/common.sh
source "$(dirname "$0")/../../lib/common.sh"
lab_init real.eso "$@"

DIR="$H/lab-eso"
kc() { timeout 30 kubectl "$@" 2>/dev/null; }
pyj() { python3 -I -c "import json, sys
d = json.load(sys.stdin)
$1"; }
h() { sha256sum | cut -c1-8; }

operator() {
    kc -n external-secrets get deploy external-secrets external-secrets-webhook external-secrets-cert-controller -o json | pyj '
ok = [i for i in d["items"] if i.get("status", {}).get("readyReplicas", 0) >= 1
      and i["spec"]["template"]["spec"]["containers"][0]["image"].split("@")[0].endswith(":v3.0.0")]
sys.exit(0 if len(ok) == 3 else 1)'
}
unsealed() {
    # bao status отвечает кодом 2, если хранилище запечатано; значение смотрим в самом ответе
    { kc -n bao exec bao-0 -- bao status -format=json || true; } | pyj 'sys.exit(0 if d.get("initialized") and d.get("sealed") is False else 1)'
}
store() {
    kc -n shop get secretstore bao -o json | pyj '
a = d["spec"]["provider"]["vault"]["auth"]
sys.exit(0 if a.get("kubernetes", {}).get("role") == "shop" and "tokenSecretRef" not in a else 1)'
}
synced() {
    kc -n shop get externalsecret db -o json | pyj '
c = [x for x in d.get("status", {}).get("conditions", []) if x["type"] == "Ready"]
sys.exit(0 if c and c[0]["status"] == "True" and c[0]["reason"] == "SecretSynced" else 1)' || return 1
    kc -n shop get secret db -o json | pyj 'sys.exit(0 if list(d.get("data", {})) == ["DATABASE_URL"] else 1)'
}
rotated() {
    local s e f old
    s="$(kc -n shop get secret db -o jsonpath='{.data.DATABASE_URL}' | base64 -d | h)" || return 1
    # shellcheck disable=SC2016  # переменная раскрывается внутри контейнера
    e="$(kc -n shop exec deploy/api -- sh -c 'printf %s "$DATABASE_URL"' | h)" || return 1
    f="$(kc -n shop exec deploy/api -- cat /secrets/DATABASE_URL | h)" || return 1
    old="$(sed -nE 's/^Secret ([0-9a-f]{8}),.*/\1/p' "$DIR/before.txt")" || return 1
    [[ -n "$old" && "$s" == "$e" && "$s" == "$f" && "$s" != "$old" ]]
}
failures() {
    grep -q 'Code: 403' "$DIR/denied.txt" && grep -q 'permission denied' "$DIR/denied.txt" || return 1
    grep -q 'Code: 503' "$DIR/sealed.txt" && grep -q 'Vault is sealed' "$DIR/sealed.txt"
}
can() { kc auth can-i create "$1.external-secrets.io" -n shop --as=dev || true; }
rights() { [[ "$(can externalsecrets)" == yes && "$(can secretstores)" == no ]]; }
clean() {
    [[ "$(stat -c %a "$DIR/init.txt")" == 600 ]] || return 1
    # пароль, который сейчас лежит в Secret, не должен встречаться в манифестах
    local url pass
    url="$(kc -n shop get secret db -o jsonpath='{.data.DATABASE_URL}' | base64 -d)" || return 1
    pass="${url#*//*:}"
    pass="${pass%%@*}"
    [[ -n "$pass" ]] || return 1
    ! cat "$DIR"/*.yaml | grep -qF -f <(printf '%s\n' "$pass")
}

check 0 "три компонента External Secrets v3.0.0 готовы" operator
check 1 "OpenBao распечатан" unsealed
check 2 "SecretStore входит через Kubernetes с ролью shop, без токена" store
check 3 "ExternalSecret db синхронизирован, в Secret один ключ DATABASE_URL" synced
check 4 "Secret, переменная и файл совпадают и отличаются от before.txt" rotated
check 5 "в denied.txt — отказ 403, в sealed.txt — 503" failures
check 6 "роль edit: ExternalSecret создавать можно, SecretStore — нет" rights
check 7 "init.txt закрыт (600), пароля в манифестах нет" clean
lab_finish
