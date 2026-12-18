#!/usr/bin/env bash
# Проверка практики «Velero: бэкап namespace с томом и восстановление» (real.velero).
# Только читает: kubectl get по объектам Velero (namespace velero), PV и подам shop в текущем контексте kubectl,
# kubectl exec с cat одного файла в поде shop/web, права файлов в ~/lab-velero.
# Бэкапы, восстановления и расписания не создаёт и не меняет; к S3 не обращается.
# Прогон 2026-12-18: Velero 1.19.0, velero-plugin-for-aws 1.15.0, kind 0.33.0 (Kubernetes 1.37.0), SeaweedFS 4.58 —
# шаги практики дословно, 8/8 (кластер kind на стенде создан с обходом cgroup v1 хоста, остальное — как в шагах).
# Негативные проверки: velero отмасштабирован в 0 — ✗ 1; credentials-velero с правами 644 — ✗ 2; расписание на паузе —
# ✗ 6; файл заказа удалён — ✗ 5; PVC без volumeType: local (том hostPath) — ✗ 3; кластер удалён — ✗ всё, кроме 2.
# Запуск: ./labs/real.velero/check.sh ЧИСЛО
set -euo pipefail
# shellcheck source=../../lib/common.sh
source "$(dirname "$0")/../../lib/common.sh"
lab_init real.velero "$@"

DIR="$H/lab-velero"
kc() { timeout 30 kubectl "$@" 2>/dev/null; }
mode() { [[ "$(stat -c '%a' "$1" 2>/dev/null)" == "$2" ]]; }
pyj() { python3 -I -c "import json, sys
d = json.load(sys.stdin)
$1"; }

bsl() { [[ "$(kc -n velero get backupstoragelocation default -o jsonpath='{.status.phase}')" == Available ]]; }
agents() {
    local ds dep
    ds="$(kc -n velero get daemonset node-agent -o jsonpath='{.status.numberReady}/{.status.desiredNumberScheduled}')" || return 1
    dep="$(kc -n velero get deployment velero -o jsonpath='{.status.readyReplicas}')" || return 1
    [[ "$ds" =~ ^([1-9][0-9]*)/([0-9]+)$ && "${BASH_REMATCH[1]}" == "${BASH_REMATCH[2]}" && "$dep" == 1 ]]
}
secrets() { mode "$DIR/credentials-velero" 600 && mode "$DIR/s3.json" 600; }
local_pv() {
    local pv
    pv="$(kc -n shop get pvc shop-data -o jsonpath='{.spec.volumeName}')" || return 1
    [[ -n "$pv" ]] || return 1
    kc get pv "$pv" -o json | pyj 'sys.exit(0 if d["spec"].get("local") and not d["spec"].get("hostPath") else 1)'
}
fs_backup() {
    local b
    b="$(kc -n velero get backups -o json | pyj '
for i in d["items"]:
    s = i["spec"]
    if i.get("status", {}).get("phase") == "Completed" and "shop" in (s.get("includedNamespaces") or []):
        print(i["metadata"]["name"])')" || return 1
    [[ -n "$b" ]] || return 1
    kc -n velero get podvolumebackups -o json | pyj "
names = set('''$b'''.split())
ok = [i for i in d['items'] if i['metadata'].get('labels', {}).get('velero.io/backup-name') in names
      and i['spec']['pod']['namespace'] == 'shop' and i.get('status', {}).get('phase') == 'Completed']
sys.exit(0 if ok else 1)"
}
restored() {
    local out
    out="$(kc -n velero get podvolumerestores -o json)" || return 1
    pyj 'sys.exit(0 if any(i["spec"]["pod"]["namespace"] == "shop" and i.get("status", {}).get("phase") == "Completed" for i in d["items"]) else 1)' <<<"$out" || return 1
    [[ "$(kc -n shop exec deploy/web -c web -- cat /usr/share/nginx/html/orders.txt)" == "order-42 paid" ]]
}
schedule() {
    kc -n velero get schedule shop-daily -o json | pyj '
s, t = d["spec"], d["spec"]["template"]
ok = (d.get("status", {}).get("phase") == "Enabled" and s["schedule"].startswith("CRON_TZ=") and t.get("ttl") == "168h0m0s"
      and t.get("defaultVolumesToFsBackup") is True and t.get("includedNamespaces") == ["shop"] and not s.get("paused"))
sys.exit(0 if ok else 1)'
}
from_schedule() {
    local out
    out="$(kc -n velero get backups -l velero.io/schedule-name=shop-daily -o jsonpath='{.items[*].status.phase}')" || return 1
    grep -qw Completed <<<"$out"
}

check 0 "хранилище бэкапов default — Available" bsl
check 1 "сервер velero и node-agent готовы" agents
check 2 "credentials-velero и s3.json с правами 600" secrets
check 3 "том shop-data — local, не hostPath" local_pv
check 4 "успешный бэкап shop с данными тома (kopia)" fs_backup
check 5 "том восстановлен, orders.txt на месте" restored
check 6 "расписание shop-daily: CRON_TZ, TTL 7 дней, тома, только shop" schedule
check 7 "есть успешный бэкап из расписания" from_schedule
lab_finish
