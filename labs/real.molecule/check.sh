#!/usr/bin/env bash
# Проверка практики «Molecule» (real.molecule).
# Только читает: версии из окружения ~/lab-molecule/venv, файлы роли и журналы в ~/lab-molecule, список контейнеров Docker.
# Саму роль не запускает: результат берёт из ci.log и сверяет, что журнал новее файлов роли.
# Прогон 2026-12-22: Molecule 26.12.0, molecule-plugins 26.11.0, ansible 14.7.0, ansible-lint 26.11.1, контейнеры Ubuntu 24.04
# и Debian 13 — шаги практики дословно с нуля, 8/8. Отличия стенда: Python 3.13 вместо 3.12 (роль с тем же набором версий
# проверена и на 3.12), хост с cgroup v1.
# Негативные проверки: нет venv — ✗ 0 и 5; в роли снова shell — ✗ 1; verify с кодом 0 — ✗ 2; test с кодом 0 — ✗ 3; упала и Ubuntu — ✗ 4;
# converge перед side_effect — ✗ 5; failed=1 или роль новее журнала — ✗ 6; контейнер web-debian остался — ✗ 7.
# Запуск: ./labs/real.molecule/check.sh ЧИСЛО
set -euo pipefail
# shellcheck source=../../lib/common.sh
source "$(dirname "$0")/../../lib/common.sh"
lab_init real.molecule "$@"

DIR="$H/lab-molecule"
W="$DIR/web"

tools() {
    "$DIR/venv/bin/python" -I -c '
from importlib.metadata import version
ok = version("molecule").startswith("26.12.") and version("molecule-plugins") and version("ansible-lint")
raise SystemExit(0 if ok else 1)'
}
idem() {
    grep -q 'Idempotence test failed' "$W/idem.txt" && grep -qF 'web : Save the release' "$W/idem.txt" || return 1
    ! grep -qE '^ *(ansible\.builtin\.)?shell:' "$W/tasks/main.yml"
}
broken() { grep -qx 'converge: код 0' "$W/broken.txt" && grep -qE '^verify: код [1-9]' "$W/broken.txt"; }
dirty() {
    grep -qx 'converge: код 0' "$W/dirty.txt" && grep -qE '^test: код [1-9]' "$W/dirty.txt" && grep -q "b'jq'" "$W/dirty.txt"
}
debian() {
    grep -q '^web-debian' "$W/debian.txt" && grep -q 'software-properties-common' "$W/debian.txt" || return 1
    ! grep -q '^web-ubuntu' "$W/debian.txt" && ! grep -q 'software-properties-common' "$W/tasks/main.yml"
}
scenario() {
    "$DIR/venv/bin/python" -I - "$W/molecule/default/molecule.yml" <<'PY'
import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
s = d["scenario"]["test_sequence"]
names = {p["name"] for p in d["platforms"]}
i = s.index("side_effect")
ok = {"web-ubuntu", "web-debian"} <= names and "idempotence" in s[:i] and "converge" in s[i:] and "verify" in s[i:]
sys.exit(0 if ok and i + s[i:].index("converge") < i + s[i:].index("verify") else 1)
PY
}
ci() {
    local log="$DIR/ci.log"
    grep -q '^Passed' "$log" && grep -qE '^default +: .*failed=0' "$log" || return 1
    grep -qE '^web-ubuntu +: .*failed=0' "$log" && grep -qE '^web-debian +: .*failed=0' "$log" || return 1
    [[ -x "$W/ci.sh" && -z "$(find "$W/tasks" "$W/templates" "$W/handlers" "$W/defaults" "$W/molecule" -type f -newer "$log")" ]]
}
clean() {
    local names
    names="$(docker ps -a --filter name=web- --format '{{.Names}}')" || return 1
    ! grep -qE '^web-(ubuntu|debian)$' <<< "$names"
}

check 0 "Molecule 26.12, драйвер Docker и ansible-lint установлены" tools
check 1 "неидемпотентная задача поймана и исправлена" idem
check 2 "verify заметил ошибку, которую converge пропустил" broken
check 3 "test нашёл забытую зависимость jq" dirty
check 4 "на Debian 13 нет лишнего пакета, из роли он убран" debian
check 5 "две системы; после side_effect идут converge и verify" scenario
check 6 "ci.sh: линтер и тест прошли на обеих системах, журнал свежий" ci
check 7 "тестовые контейнеры удалены" clean
lab_finish
