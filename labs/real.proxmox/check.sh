#!/usr/bin/env bash
# Проверка практики «Proxmox VE: шаблон с cloud-init, клон, снапшот, бэкап и API-токен» (real.proxmox).
# Запуск на узле Proxmox VE от root (или через sudo). Только читает: pveversion, файлы /etc/apt/sources.list.d,
# qm config / status / listsnapshot, pvesm status / list, pveum user token list и acl list. Ничего не меняет.
# Запуск: sudo ./labs/real.proxmox/check.sh ЧИСЛО
set -euo pipefail
# shellcheck source=../../lib/common.sh
source "$(dirname "$0")/../../lib/common.sh"
lab_init real.proxmox "$@"

TPL=9000
VM=101

pve9() { local v; v="$(pveversion 2>/dev/null)" || return 1; [[ "$v" == pve-manager/9.* ]]; }
repos() {
    local sub
    sub="$(as_root pvesubscription get 2>/dev/null)" || return $?
    grep -q '^status: active' <<<"$sub" && return 0
    grep -qs '^Enabled: false' /etc/apt/sources.list.d/pve-enterprise.sources || return 1
    grep -qs 'pve-no-subscription' /etc/apt/sources.list.d/*.sources /etc/apt/sources.list.d/*.list
}
template() {
    local c
    c="$(as_root qm config "$TPL")" || return $?
    grep -q '^template: 1$' <<<"$c" && grep -Eq '^(ide|scsi|sata)[0-9]+: .*cloudinit' <<<"$c"
}
linked_running() {
    local c s
    c="$(as_root qm config "$VM")" || return $?
    s="$(as_root qm status "$VM")" || return $?
    grep -Eq '^scsi0: .*base-'"$TPL"'-disk' <<<"$c" && [[ "$s" == "status: running" ]]
}
cloudinit() {
    local c
    c="$(as_root qm config "$VM")" || return $?
    grep -q '^ipconfig0: ip=' <<<"$c" && grep -q '^sshkeys: ' <<<"$c"
}
snapshot() { as_root qm listsnapshot "$VM" | grep -q 'before-upgrade'; }
backup() {
    local st
    for st in $(as_root pvesm status --content backup | awk 'NR > 1 && $3 == "active" { print $1 }'); do
        as_root pvesm list "$st" --content backup --vmid "$VM" | grep -q "vzdump-qemu-$VM-" && return 0
    done
    return 1
}
token() {
    as_root pveum user token list automation@pve 2>/dev/null | grep -Eq '^\| tf +\|' || return 1
    as_root pveum acl list | grep -E '/vms' | grep -E 'PVEVMAdmin' | grep -q 'automation@pve'
}

check 0 "это узел Proxmox VE 9" pve9
check 1 "обновления без подписки: enterprise выключен, pve-no-subscription подключён (или подписка активна)" repos
check 2 "ВМ $TPL — шаблон с диском cloud-init" template
check 3 "ВМ $VM — связанный клон шаблона $TPL, работает" linked_running
check 4 "у ВМ $VM заданы ipconfig0 и ключ SSH для cloud-init" cloudinit
check 5 "у ВМ $VM есть снапшот before-upgrade" snapshot
check 6 "есть бэкап vzdump ВМ $VM" backup
check 7 "у automation@pve есть токен tf и роль PVEVMAdmin на /vms" token
lab_finish
