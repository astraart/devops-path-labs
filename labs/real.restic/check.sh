#!/usr/bin/env bash
# Проверка практики «restic: бэкап на rest-server в режиме append-only» (real.restic).
# Только читает: версию restic, права на /etc/restic, параметры контейнера rest_server (docker inspect),
# ответ rest-server на 127.0.0.1:8000 без пароля, список снимков (restic snapshots --no-lock — без блокировки
# репозитория) и состояние таймера systemd. Ничего не запускает и не меняет.
# Запуск: sudo ./labs/real.restic/check.sh ЧИСЛО
set -euo pipefail
# shellcheck source=../../lib/common.sh
source "$(dirname "$0")/../../lib/common.sh"
lab_init real.restic "$@"

dk() { docker "$@" 2>/dev/null || as_root docker "$@"; }
# restic с переменными из /etc/restic/env — файл читает только root.
# timeout: если rest-server недоступен, restic повторяет запросы до 15 минут; проверке хватит 30 секунд.
rs() { as_root bash -c 'set -a; . /etc/restic/env; set +a; exec timeout 30 restic "$@"' restic "$@"; }

version() {
    local v
    v="$(restic version)" || return 1
    [[ "$v" =~ ^restic\ 0\.([0-9]+)\. ]] && ((BASH_REMATCH[1] >= 17))
}
secrets() {
    local f st
    for f in /etc/restic/password /etc/restic/env; do
        st="$(as_root stat -c '%a %U' "$f")" || return $?
        [[ "$st" == "600 root" ]] || return 1
    done
}
server() {
    local out
    out="$(dk inspect -f '{{.State.Running}} {{range .Config.Env}}{{.}} {{end}}' rest_server)" || return $?
    [[ "$out" == true* ]] && grep -q -- '--append-only' <<<"$out" && grep -q -- '--private-repos' <<<"$out"
}
auth() { [[ "$(curl -s -o /dev/null -m 3 -w '%{http_code}' http://127.0.0.1:8000/web1/config)" == 401 ]]; }
files_snapshot() {
    local out
    out="$(rs snapshots --no-lock --tag files --json)" || return $?
    grep -q '"/etc"' <<<"$out"
}
packages_snapshot() {
    local out
    out="$(rs snapshots --no-lock --tag packages --json)" || return $?
    grep -q '"/packages.txt"' <<<"$out"
}
timer() { [[ "$(systemctl is-enabled restic-backup.timer 2>/dev/null)" == enabled ]]; }

check 0 "restic 0.17 или новее — есть --stdin-from-command" version
check 1 "/etc/restic/password и /etc/restic/env: владелец root, права 600" secrets
check 2 "rest_server работает с --append-only и --private-repos" server
check 3 "без пароля rest-server отвечает 401" auth
check 4 "в репозитории есть снимок /etc с тегом files" files_snapshot
check 5 "в репозитории есть снимок /packages.txt с тегом packages" packages_snapshot
check 6 "таймер restic-backup.timer включён" timer
lab_finish
