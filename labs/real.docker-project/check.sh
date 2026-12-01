#!/usr/bin/env bash
# Проверка мини-проекта «Стек notes-api в Compose с бэкапами» (real.docker-project).
# Только читает: репозиторий ~/notes-stack, docker ps, inspect, port и GET-запрос к localhost.
# Запуск: ./labs/real.docker-project/check.sh ЧИСЛО
set -euo pipefail
# shellcheck source=../../lib/common.sh
source "$(dirname "$0")/../../lib/common.sh"
lab_init real.docker-project "$@"

R="$H/notes-stack"
g() { as_user git -C "$R" "$@"; }
dk() { docker "$@" 2>/dev/null || as_root docker "$@"; }
cid() {
    local id
    id="$(dk ps -q --filter label=com.docker.compose.project=notes-stack --filter "label=com.docker.compose.service=$1")" || return $?
    [[ -n "$id" ]] && echo "$id"
}

running() {
    local d s
    cid proxy >/dev/null && cid app >/dev/null || return 1
    d="$(cid db)" || return 1
    s="$(dk inspect -f '{{.State.Health.Status}}' "$d")" || return $?
    [[ "$s" == "healthy" ]]
}
ports() {
    local a d p out
    a="$(cid app)" && d="$(cid db)" && p="$(cid proxy)" || return 1
    out="$(dk port "$a")$(dk port "$d")" || return $?
    [[ -z "$out" && "$(dk port "$p" 80/tcp)" == "127.0.0.1:8090" ]]
}
ready() { [[ "$(curl -fsS -m 5 http://127.0.0.1:8090/readyz)" == "ready" ]]; }
nonroot() { local a u; a="$(cid app)" || return 1; u="$(dk inspect -f '{{.Config.User}}' "$a")" || return $?; [[ -n "$u" && ! "$u" =~ ^(root|0)(:.*)?$ ]]; }
volume() { local d out; d="$(cid db)" || return 1; out="$(dk inspect -f '{{range .Mounts}}{{.Type}} {{.Destination}}{{println}}{{end}}' "$d")" || return $?; grep -Eq '^volume /var/lib/postgresql(/data)?$' <<<"$out"; }
secrets() {
    local tracked
    tracked="$(g ls-files)" || return 1
    grep -qx '.env.example' <<<"$tracked" && ! grep -qx '.env' <<<"$tracked" || return 1
    ! grep -Eq 'PASSWORD[[:space:]]*[:=][[:space:]]*["'"'"']?[^$"'"'"'[:space:]{]' "$R/compose.yaml" || return 1
    # и пароля внутри строки подключения postgres://user:пароль@host
    ! grep -Eq 'postgres(ql)?://[^:/@[:space:]]+:[^$@{[:space:]][^@[:space:]]*@' "$R/compose.yaml"
}
backup() {
    local f
    f="$(find "$R/backups" -maxdepth 1 -name '*.dump' -size +0 -printf '%T@ %p\n' 2>/dev/null | sort -n | awk 'END { print $2 }')"
    [[ -n "$f" && "$(head -c 5 "$f")" == "PGDMP" ]]
}
scripts() {
    command -v shellcheck >/dev/null || return 1
    [[ -x "$R/scripts/backup.sh" && -x "$R/scripts/restore.sh" ]] && shellcheck "$R/scripts/backup.sh" "$R/scripts/restore.sh"
}
readme() { local f="$R/README.md"; grep -Eq '^## .*[Зз]апуск' "$f" && grep -Eq '^## .*[Бб]экап' "$f" && grep -Eq '^## .*[Вв]осстановлен' "$f"; }
repo() {
    local out n
    out="$(g status --porcelain)" || return 1
    n="$(g rev-list --count HEAD)" || return 1
    [[ -z "$out" && "$n" -ge 3 ]] && g check-ignore -q --no-index backups/x.dump
}

check 0 "стек notes-stack запущен: proxy, app и db, у db статус healthy" running
check 1 "наружу открыт только proxy, и только на 127.0.0.1:8090" ports
check 2 "через proxy /readyz отвечает ready — приложение видит базу" ready
check 3 "app работает не от root" nonroot
check 4 "данные PostgreSQL — в именованном томе" volume
check 5 "секреты вне git: .env.example в репозитории, .env — нет, в compose.yaml нет паролей" secrets
check 6 "в backups/ есть дамп в формате custom (начинается с PGDMP)" backup
check 7 "scripts/backup.sh и scripts/restore.sh исполняемые и проходят shellcheck" scripts
check 8 "README: разделы о запуске, бэкапе и восстановлении" readme
check 9 "всё закоммичено (3 коммита и больше), backups/ в .gitignore" repo
lab_finish
