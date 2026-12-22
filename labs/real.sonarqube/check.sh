#!/usr/bin/env bash
# Проверка практики «SonarQube» (real.sonarqube).
# Только читает: запросы GET к SonarQube на 127.0.0.1:9000 (пароль admin берётся из ~/lab-sonar/.env и передаётся curl
# через stdin), файлы в ~/lab-sonar. Попытка входа admin/admin — тоже GET, она ничего не меняет.
# Прогон 2026-12-22: SonarQube Community Build 26.12.0.136340, PostgreSQL 16, sonar-scanner-cli 12, pytest 9.0.2, pytest-cov 7.1.0 —
# шаги практики дословно с нуля, 8/8. Отличия стенда: лимит файлов в песочнице нельзя поднять до 131072, поэтому блок ulimits
# снят, а проверки Elasticsearch при старте отключены (SONAR_ES_BOOTSTRAP_CHECKS_DISABLE); том data лежал в памяти (tmpfs).
# Негативные проверки: сервер остановлен — ✗ 0, 1, 2, 5, 6; неверный пароль в .env — ✗ 0, 2, 5, 6; токен отозван — ✗ 2; в small.txt
# покрытие 90 — ✗ 3; version.txt с провалом — ✗ 4; период по умолчанию — ✗ 5; restored.txt с другими цифрами или права 644
# у .env — ✗ 7.
# Запуск: ./labs/real.sonarqube/check.sh ЧИСЛО
set -euo pipefail
# shellcheck source=../../lib/common.sh
source "$(dirname "$0")/../../lib/common.sh"
lab_init real.sonarqube "$@"

DIR="$H/lab-sonar"
S=http://127.0.0.1:9000
val() { sed -n "s/^$1=//p" "$DIR/.env" | tail -n 1; }
api() { printf 'user = "admin:%s"\n' "$(val ADMIN_PASSWORD)" | curl -fsS -m 20 -K - "$S/api/$1"; }
pyj() { python3 -I -c "import json, sys
d = json.load(sys.stdin)
$1"; }

server() {
    api system/info | pyj '
s = d["System"]
sys.exit(0 if s["Version"].startswith("26.12.") and d["Database"]["Database"] == "PostgreSQL" else 1)' || return 1
    curl -fsS -m 20 "$S/api/system/status" | pyj 'sys.exit(0 if d["status"] == "UP" else 1)'
}
closed() {
    [[ "$(curl -s -m 20 -o /dev/null -w '%{http_code}' "$S/api/projects/search")" == 401 ]] || return 1
    curl -fsS -m 20 -u admin:admin "$S/api/authentication/validate" | pyj 'sys.exit(0 if d["valid"] is False else 1)'
}
token() {
    api user_tokens/search | pyj '
ok = [t for t in d["userTokens"] if t["name"] == "ci" and t["type"] == "PROJECT_ANALYSIS_TOKEN"
      and t.get("project", {}).get("key") == "shop" and t.get("expirationDate") and not t.get("isExpired")]
sys.exit(0 if ok else 1)'
}
# has ФАЙЛ КОД СТАТУС — одна и та же запись содержит код сканера и статус ворот
has() { grep -qE "^код $2: QUALITY GATE STATUS: $3\$" "$DIR/$1"; }
traps() {
    has first.txt 0 PASSED && grep -qE '(^|; )coverage 0\.0;' "$DIR/first.txt" || return 1
    has small.txt 0 PASSED || return 1
    local cov
    cov="$(grep -oE 'new_coverage [0-9]+' "$DIR/small.txt" | cut -d' ' -f2)" || return 1
    [[ -n "$cov" ]] && (( cov < 80 ))
}
version() {
    has failed.txt 3 FAILED && has version.txt 0 PASSED && grep -qE '(^|; )new_lines 0;' "$DIR/version.txt"
}
period() {
    api 'new_code_periods/show?project=shop&branch=main' | pyj 'sys.exit(0 if d["type"] == "NUMBER_OF_DAYS" and d["value"] == "30" else 1)'
}
fixed() {
    api 'measures/component?component=shop&metricKeys=coverage,violations' | pyj '
m = {x["metric"]: float(x["value"]) for x in d["component"]["measures"]}
sys.exit(0 if m.get("coverage", 0) >= 80 and m.get("violations") == 0 else 1)' || return 1
    api 'qualitygates/project_status?projectKey=shop' | pyj 'sys.exit(0 if d["projectStatus"]["status"] == "OK" else 1)'
}
restored() {
    [[ "$(stat -c %a "$DIR/.env")" == 600 ]] || return 1
    [[ "$(head -c 5 "$DIR/sonar.dump")" == PGDMP && "$DIR/restored.txt" -nt "$DIR/sonar.dump" ]] || return 1
    grep -qF 'coverage ' "$DIR/restored.txt" && [[ "$(cat "$DIR/restored.txt")" == "$(tail -n 1 "$DIR/fixed.txt")" ]]
}

check 0 "SonarQube 26.12 работает с базой PostgreSQL" server
check 1 "без входа ответ 401, пароль admin/admin не подходит" closed
check 2 "токен ci: только анализ проекта shop, со сроком действия" token
check 3 "первый анализ и мелкая правка прошли ворота без нужного покрытия" traps
check 4 "большая правка — код 3; со сменой версии тот же код прошёл" version
check 5 "новый код — последние 30 дней" period
check 6 "покрытие не ниже 80%, замечаний нет, ворота OK" fixed
check 7 "есть копия базы, цифры на месте после потери индекса, .env закрыт" restored
lab_finish
