#!/usr/bin/env bash
# Проверка практики «Образ Packer + cloud-init: веб-сервер из облачного образа Ubuntu» (real.packer).
# Только читает: шаблон и результат сборки в ~/packer-lab, ВМ из образа — через 127.0.0.1:8080.
# Запуск: ./labs/real.packer/check.sh ЧИСЛО
set -euo pipefail
# shellcheck source=../../lib/common.sh
source "$(dirname "$0")/../../lib/common.sh"
lab_init real.packer "$@"

LAB="$H/packer-lab"
# Packer без похода в сеть: CHECKPOINT_DISABLE отключает проверку новых версий.
pk() { (cd "$LAB" && as_user env CHECKPOINT_DISABLE=1 packer "$@"); }

plugin_ok() { local out; out="$(pk plugins installed)"; grep -q 'github.com/hashicorp/qemu/' <<<"$out"; }
# После сборки каталог output-ubuntu-web-ВЕРСИЯ уже есть, и validate отказывает: «Output directory … already exists».
# Поэтому проверяем шаблон с другой версией — это та же полная проверка, только с новым именем каталога.
valid() { pk validate -var version=check . >/dev/null; }
formatted() { pk fmt -check . >/dev/null; }
# manifest.json пишет post-processor "manifest": путь к образу — в поле name, относительно ~/packer-lab.
image_ok() {
    local name info
    name="$(grep -o '"name": *"[^"]*\.qcow2"' "$LAB/manifest.json" | tail -1 | cut -d'"' -f4)"
    [[ -n "$name" && -f "$LAB/$name" ]] || return 1
    # -U: образ открыт запущенной ВМ, читаем его без блокировки.
    info="$(qemu-img info -U --output=json "$LAB/$name")"
    grep -q '"format": *"qcow2"' <<<"$info"
}
page() { local out; out="$(curl -fsS -m 5 http://127.0.0.1:8080/)"; grep -q 'образ собран Packer' <<<"$out"; }
# info.txt пишет runcmd из vm-seed/user-data при первой загрузке новой машины.
fresh() {
    local out
    out="$(curl -fsS -m 5 http://127.0.0.1:8080/info.txt)"
    grep -qx 'instance=lab-vm-1' <<<"$out" && grep -qx 'packer-user=absent' <<<"$out" && grep -q '^image=.' <<<"$out"
}

check 0 "Packer и плагин qemu установлены" plugin_ok
check 1 "шаблон в ~/packer-lab проходит packer validate" valid
check 2 "шаблон отформатирован: packer fmt -check" formatted
check 3 "образ собран: manifest.json указывает на файл qcow2" image_ok
check 4 "ВМ из образа отдаёт страницу на 127.0.0.1:8080" page
check 5 "cloud-init отработал на новой машине: instance=lab-vm-1, пользователя packer в образе нет" fresh
lab_finish
