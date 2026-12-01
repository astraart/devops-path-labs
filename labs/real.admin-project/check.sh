#!/usr/bin/env bash
# Проверка мини-проекта «Идемпотентная настройка сервера» (real.admin-project).
# Только читает: репозиторий ~/server-bootstrap, sshd -T, swapon, sysctl, файлы пользователя deploy.
# Запуск: sudo ./labs/real.admin-project/check.sh ЧИСЛО
set -euo pipefail
# shellcheck source=../../lib/common.sh
source "$(dirname "$0")/../../lib/common.sh"
lab_init real.admin-project "$@"

R="$H/server-bootstrap"
S="$R/bootstrap.sh"
g() { as_user git -C "$R" "$@"; }

script() {
    [[ -x "$S" ]] && grep -q '^set -euo pipefail' "$S" || return 1
    command -v shellcheck >/dev/null && shellcheck "$S"
}
deploy() {
    local home ssh keys
    id -nG deploy | tr ' ' '\n' | grep -qx sudo || return 1
    home="$(getent passwd deploy | cut -d: -f6)"
    ssh="$(as_root stat -c '%U %a' "$home/.ssh")" || return $?
    keys="$(as_root stat -c '%U %a' "$home/.ssh/authorized_keys")" || return $?
    [[ "$ssh" == "deploy 700" && "$keys" == "deploy 600" ]]
}
# Повторный запуск не размножает строки: в authorized_keys и fstab нет дублей.
no_dups() {
    local home d
    home="$(getent passwd deploy | cut -d: -f6)" || return 1
    d="$(as_root sort "$home/.ssh/authorized_keys" | uniq -d)" || return $?
    [[ -z "$d" ]] || return 1
    [[ "$(grep -Ec '^[[:space:]]*/swapfile[[:space:]]' /etc/fstab)" == "1" ]]
}
sshd_conf() {
    local out
    out="$(as_root sshd -T)" || return $?
    grep -qx 'passwordauthentication no' <<<"$out" && grep -qx 'permitrootlogin no' <<<"$out"
}
swap() { local out; out="$(swapon --show=NAME --noheadings)" || return 1; grep -qx '/swapfile' <<<"$out"; }
swappiness() {
    [[ "$(sysctl -n vm.swappiness)" == "10" ]] || return 1
    grep -Eqs '^[[:space:]]*vm\.swappiness[[:space:]]*=[[:space:]]*10[[:space:]]*$' /etc/sysctl.d/*.conf
}
readme() { local f="$R/README.md"; grep -Eq '^## .*[Зз]апуск' "$f" && grep -Eq '^## .*[Пп]овторн' "$f"; }
repo() { local out n; out="$(g status --porcelain)" || return 1; n="$(g rev-list --count HEAD)" || return 1; [[ -z "$out" && "$n" -ge 2 ]]; }

check 0 "bootstrap.sh исполняемый, со строгим режимом и без замечаний shellcheck" script
check 1 "пользователь deploy в группе sudo, ~/.ssh — 700, authorized_keys — 600, владелец deploy" deploy
check 2 "повторный запуск ничего не задваивает: в authorized_keys и fstab нет дублей" no_dups
check 3 "sshd: вход по паролю и вход root выключены (sshd -T)" sshd_conf
check 4 "swap-файл /swapfile включён" swap
check 5 "vm.swappiness = 10 и записан в /etc/sysctl.d" swappiness
check 6 "README: разделы о запуске и повторном запуске" readme
check 7 "репозиторий закоммичен, коммитов два и больше" repo
lab_finish
