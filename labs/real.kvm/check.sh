#!/usr/bin/env bash
# Проверка практики «KVM и libvirt: ВМ из облачного образа» (real.kvm).
# Только читает: /dev/kvm и состояние libvirt через virsh (net-info, vol-dumpxml, dominfo, domblklist,
# snapshot-list, domifaddr) на qemu:///system. Ничего не запускает и не меняет.
# Запуск: ./labs/real.kvm/check.sh ЧИСЛО
set -euo pipefail
# shellcheck source=../../lib/common.sh
source "$(dirname "$0")/../../lib/common.sh"
lab_init real.kvm "$@"

VM="lab-vm"
v() { virsh -q -c qemu:///system "$@" 2>/dev/null || as_root virsh -q -c qemu:///system "$@"; }

kvm() { [[ -c /dev/kvm ]]; }
network() {
    local out
    out="$(v net-info default)" || return $?
    grep -Eq '^Active:[[:space:]]+yes' <<<"$out" && grep -Eq '^Autostart:[[:space:]]+yes' <<<"$out"
}
thin_disk() {
    local out
    out="$(v vol-dumpxml "$VM.qcow2" default)" || return $?
    grep -q "<backingStore>" <<<"$out" && grep -q "noble-base.qcow2</path>" <<<"$out"
}
running() {
    local out
    out="$(v dominfo "$VM")" || return $?
    grep -Eq '^State:[[:space:]]+running' <<<"$out" && grep -Eq '^Autostart:[[:space:]]+enable' <<<"$out"
}
no_iso() {
    local out
    out="$(v domblklist "$VM")" || return $?
    ! grep -q 'cloudinit\.iso' <<<"$out"
}
snapshot() { v snapshot-list "$VM" --name | grep -qx clean; }
address() { v domifaddr "$VM" | grep -Eq 'ipv4[[:space:]]+192\.168\.122\.[0-9]+/'; }

check 0 "есть /dev/kvm — аппаратная виртуализация доступна" kvm
check 1 "сеть default активна и запускается вместе с хостом" network
check 2 "том lab-vm.qcow2 в пуле default — надстройка над noble-base.qcow2" thin_disk
check 3 "ВМ lab-vm работает и стоит в автозапуске" running
check 4 "временный ISO cloud-init от virt-install больше не подключён" no_iso
check 5 "у lab-vm есть снапшот clean" snapshot
check 6 "lab-vm получила адрес в сети default" address
lab_finish
