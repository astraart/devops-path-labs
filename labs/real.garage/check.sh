#!/usr/bin/env bash
# Проверка практики «Garage: своё S3 на трёх узлах» (real.garage).
# Только читает: garage status, layout show, bucket info, block list-errors, /health и /metrics на 127.0.0.1,
# чтение объекта ключом reader, список файлов в ~/lab-garage.
# Прогон 2026-12-22: dxflrs/garage:v2.6.0, три узла в Docker Compose, AWS CLI 2.44.6 — шаги практики дословно, проверка 7/7.
# Негативные проверки: неприменённая схема — ✗ 1; у reader право записи — ✗ 2; другая сумма в big.sha256 — ✗ 3;
# нет файла .corrupted — ✗ 4; на g3 не хватает блока — ✗ 5; credentials с правами 644 — ✗ 6; g2 остановлен — ✗ 0, 2, 3, 4.
# Запуск: ./labs/real.garage/check.sh ЧИСЛО
set -euo pipefail
# shellcheck source=../../lib/common.sh
source "$(dirname "$0")/../../lib/common.sh"
lab_init real.garage "$@"

DIR="$H/lab-garage"
cd "$DIR" 2>/dev/null || true

g() { timeout 20 docker compose exec -T -e RUST_LOG=garage=error "g$1" /garage "${@:2}" </dev/null 2>/dev/null; }
sum_via() {
    AWS_SHARED_CREDENTIALS_FILE="$DIR/credentials" AWS_MAX_ATTEMPTS=1 timeout 40 \
        aws --profile reader --region garage --endpoint-url "http://127.0.0.1:$1" \
        s3 cp --no-progress s3://backups/big.bin - </dev/null 2>/dev/null | sha256sum | cut -d ' ' -f 1
}
blocks() { find "$DIR/g$1/data" -type f -size +0 ! -name '*.corrupted' ! -name garage-marker | wc -l; }

healthy() {
    local metrics n
    for n in 1 2 3; do g "$n" --version | grep -q 'v2\.6\.' || return 1; done
    [[ "$(g 1 status | sed -n '/ HEALTHY NODES/,/^$/p' | grep -cE '^[0-9a-f]{16} ')" == 3 ]] || return 1
    [[ "$(curl -s -m 10 http://127.0.0.1:3903/health)" == *"fully operational"* ]] || return 1
    # токен — через stdin, чтобы его не было в списке процессов
    metrics="$(sed -n 's/^GARAGE_METRICS_TOKEN=\(.*\)/header = "Authorization: Bearer \1"/p' "$DIR/.env" |
        curl -s -m 10 -K - http://127.0.0.1:3903/metrics)"
    grep -q '^cluster_healthy 1$' <<<"$metrics"
}
layout() {
    local out version
    grep -q '^replication_factor = 3' "$DIR/garage.toml" || return 1
    out="$(g 1 layout show)"
    version="$(sed -n 's/^Current cluster layout version: //p' <<<"$out")"
    [[ "$version" =~ ^[0-9]+$ && "$version" -ge 2 ]] || return 1
    [[ "$(grep -oE '\bdc[123]\b' <<<"$out" | sort -u | wc -l)" == 3 ]] || return 1
    ! grep -q 'STAGED ROLE CHANGES' <<<"$out"
}
rights() {
    local info
    info="$(g 1 bucket info backups | sed -n '/KEYS FOR THIS BUCKET/,$p')"
    grep -Eq '^RW +GK[0-9a-f]+ +writer' <<<"$info" || return 1
    grep -Eq '^R +GK[0-9a-f]+ +reader' <<<"$info" || return 1
    [[ "$(curl -s -m 10 -o /dev/null -w '%{http_code}' http://127.0.0.1:3900/backups/big.bin)" == 403 ]]
}
object() {
    local want
    want="$(cut -d ' ' -f 1 "$DIR/big.sha256")"
    [[ ${#want} == 64 && "$(sum_via 3900)" == "$want" && "$(sum_via 3920)" == "$want" ]]
}
scrubbed() {
    [[ -n "$(find "$DIR/g2/data" -name '*.corrupted')" ]] || return 1
    local n errors
    for n in 1 2 3; do
        errors="$(g "$n" block list-errors)" || return 1
        [[ "$(tail -n +2 <<<"$errors" | grep -c .)" == 0 ]] || return 1
    done
}
three_copies() {
    local a
    a="$(blocks 1)"
    [[ "$a" -ge 29 && "$(blocks 2)" == "$a" && "$(blocks 3)" == "$a" ]]
}
secrets() {
    [[ "$(stat -c %a "$DIR/.env")" == 600 && "$(stat -c %a "$DIR/credentials")" == 600 ]] || return 1
    ! grep -Eq '^ *(rpc_secret|admin_token|metrics_token) *=' "$DIR/garage.toml"
}

check 0 "три узла Garage 2.6 на связи, кластер полностью исправен" healthy
check 1 "три копии в трёх зонах, схема версии 2 или выше применена" layout
check 2 "writer пишет, reader только читает, без ключа — 403" rights
check 3 "big.bin читается через g1 и g3, сумма совпала" object
check 4 "scrub нашёл испорченный блок, ошибок не осталось" scrubbed
check 5 "после замены узла блоков на всех трёх поровну" three_copies
check 6 "секреты закрыты правами и не лежат в garage.toml" secrets
lab_finish
