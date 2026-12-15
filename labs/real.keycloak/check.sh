#!/usr/bin/env bash
# Проверка практики «Keycloak: realm, клиенты, PKCE и экспорт» (real.keycloak).
# Только читает: запросы к Keycloak на 127.0.0.1:8080 и 127.0.0.1:9000, список слушающих портов (ss),
# права и содержимое файлов в ~/lab-keycloak. Секрет orders-api берётся из ~/lab-keycloak/orders-api.secret
# и передаётся curl через stdin, а не в командной строке. Запросы к /auth и /token не создают и не меняют
# объектов в Keycloak: проверяются отказы (нет PKCE, поток password, чужой redirect_uri).
# Запуск: ./labs/real.keycloak/check.sh ЧИСЛО
set -euo pipefail
# shellcheck source=../../lib/common.sh
source "$(dirname "$0")/../../lib/common.sh"
lab_init real.keycloak "$@"

DIR="$H/lab-keycloak"
KC=http://127.0.0.1:8080/realms/shop
OIDC="$KC/protocol/openid-connect"

json() { python3 -I -c "import json, sys; d = json.load(sys.stdin); sys.exit(0 if ($1) else 1)"; }
mode() { [[ "$(stat -c '%a' "$1" 2>/dev/null)" == "$2" ]]; }

ready() { curl -s -m 5 http://127.0.0.1:9000/health/ready | json 'd.get("status") == "UP"'; }
local_only() {
    local out
    out="$(ss -ltnH)" || return 1
    grep -qE '127\.0\.0\.1:8080 ' <<<"$out" && grep -qE '127\.0\.0\.1:9000 ' <<<"$out" &&
        ! grep -qE '(0\.0\.0\.0|\[::\]|\*):(8080|9000) ' <<<"$out"
}
realm() {
    curl -s -m 5 "$KC/.well-known/openid-configuration" |
        json 'd["issuer"].endswith("/realms/shop") and "S256" in d["code_challenge_methods_supported"]'
}
service_token() {
    local secret out
    mode "$DIR/orders-api.secret" 600 || return 1
    secret="$(tr -d '\n' < "$DIR/orders-api.secret")"
    [[ -n "$secret" ]] || return 1
    out="$(printf 'user = "orders-api:%s"\n' "$secret" | curl -s -m 10 --config - -d grant_type=client_credentials "$OIDC/token")" || return 1
    python3 -I -c '
import base64, json, sys
t = json.load(sys.stdin)["access_token"].split(".")[1]
d = json.loads(base64.urlsafe_b64decode(t + "=" * (-len(t) % 4)))
sys.exit(0 if d.get("azp") == "orders-api" and "orders-write" in d.get("realm_access", {}).get("roles", []) else 1)
' <<<"$out"
}
pkce_required() {
    local loc
    loc="$(curl -s -m 5 -o /dev/null -w '%{redirect_url}' "$OIDC/auth?client_id=shop-web&response_type=code&scope=openid&redirect_uri=http://localhost:3000/callback&state=check")" || return 1
    [[ "$loc" == http://localhost:3000/callback?* && "$loc" == *error=invalid_request* && "$loc" == *code_challenge_method* ]]
}
no_password_grant() {
    local out
    out="$(curl -s -m 5 -w ' %{http_code}' -d grant_type=password -d client_id=shop-web -d username=nobody -d password=x "$OIDC/token")" || return 1
    [[ "$out" == *"Client not allowed for direct access grants"*" 400" ]]
}
strict_redirect() {
    [[ "$(curl -s -m 5 -o /dev/null -w '%{http_code}' "$OIDC/auth?client_id=shop-web&response_type=code&scope=openid&redirect_uri=https://evil.example/cb&state=check&code_challenge=x&code_challenge_method=S256")" == 400 ]]
}
export_ok() {
    local f="$DIR/export/shop-realm.json"
    mode "$DIR/export" 700 && mode "$f" 600 || return 1
    json 'd.get("realm") == "shop" and d.get("bruteForceProtected") is True and 0 < d.get("failureFactor", 99) <= 5' < "$f"
}

check 0 "Keycloak готов: /health/ready на 127.0.0.1:9000 отвечает UP" ready
check 1 "порты 8080 и 9000 слушают только 127.0.0.1" local_only
check 2 "realm shop отдаёт discovery, PKCE S256 поддерживается" realm
check 3 "orders-api получает токен по client_credentials, в нём роль orders-write; секрет в файле с правами 600" service_token
check 4 "shop-web требует PKCE: без code_challenge — invalid_request" pkce_required
check 5 "shop-web не принимает поток password" no_password_grant
check 6 "shop-web не отдаёт код на чужой redirect_uri" strict_redirect
check 7 "экспорт realm в ~/lab-keycloak/export с правами 700/600, защита от подбора включена (failureFactor ≤ 5)" export_ok
lab_finish
