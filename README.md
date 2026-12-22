# devops-path-labs

Репозиторий-спутник приложения DevOps Path. Его клонируют на свою учебную машину: длинные файлы не нужно перепечатывать с телефона, а практики «На реальном сервере» проверяются скриптом.

> **Запускайте скрипты только на учебной машине** (Multipass, WSL2, учебный VPS), а не на рабочем сервере. Прочитайте скрипт перед запуском — они короткие и с комментариями.

## Что внутри

| Путь | Что это |
|---|---|
| `labs/<практика>/check.sh` | проверка практики: печатает, что выполнено, и код для приложения |
| `labs/<практика>-fix/break.sh` | учебная поломка для ступени «Почини сломанное» — только для учебной машины |
| `labs/<практика>-project/check.sh` | проверка мини-проекта: ваш репозиторий (`~/notes-stack`, `~/server-bootstrap`) и состояние машины |
| `labs/real.zabbix/check.sh`, `labs/real.patroni/check.sh`, `labs/real.packer/check.sh`, `labs/real.opensearch/check.sh`, `labs/real.kvm/check.sh`, `labs/real.proxmox/check.sh`, `labs/real.keepalived/check.sh`, `labs/real.restic/check.sh`, `labs/real.keycloak/check.sh`, `labs/real.otel/check.sh`, `labs/real.kafka/check.sh`, `labs/real.velero/check.sh`, `labs/real.victoriametrics/check.sh`, `labs/real.kyverno/check.sh`, `labs/real.clickhouse/check.sh`, `labs/real.istio/check.sh`, `labs/real.redis/check.sh`, `labs/real.rabbitmq/check.sh`, `labs/real.garage/check.sh`, `labs/real.pgbackrest/check.sh`, `labs/real.cilium/check.sh`, `labs/real.eso/check.sh`, `labs/real.sonarqube/check.sh`, `labs/real.molecule/check.sh` | мини-проекты по темам: Zabbix 7.0 в Docker Compose (читает базу Zabbix через `docker exec … psql`, только `SELECT`), кластер Patroni с etcd и HAProxy (читает REST API Patroni, здоровье etcd и статистику HAProxy на `127.0.0.1`) и образ Packer с cloud-init (`packer validate` и `fmt -check` шаблона в `~/packer-lab`, `qemu-img info -U` образа, страница ВМ из образа на `127.0.0.1:8080`), OpenSearch с Fluent Bit (запросы GET к OpenSearch на `127.0.0.1:9200` и Dashboards на `127.0.0.1:5601`; пароль admin читается из `~/lab-opensearch/.env` и передаётся curl через stdin) и KVM с libvirt (`/dev/kvm` и состояние `qemu:///system` через `virsh`: сеть, том, ВМ, снапшот) и Proxmox VE (запуск на узле от root: `qm config/status/listsnapshot`, `pvesm list`, `pveum` — только чтение), пара балансировщиков с Keepalived (`ip netns`, `keepalived -t` по конфигурациям, адреса узлов и `curl` к `127.0.0.1:8404/health` внутри пространств lb1 и lb2) и restic с rest-server (`docker inspect`, код ответа rest-server на `127.0.0.1:8000`, `restic snapshots --no-lock` с переменными из `/etc/restic/env`, `systemctl is-enabled`), Keycloak (запросы к `127.0.0.1:8080` и `127.0.0.1:9000`: discovery, токен сервиса по client_credentials с секретом из `~/lab-keycloak/orders-api.secret` через stdin curl, отказы без PKCE, для потока password и чужого redirect_uri; `ss -ltn`, права и содержимое экспорта realm) и OpenTelemetry (health_check и метрики Collector на `127.0.0.1:13133` и `127.0.0.1:8888`, API v3 Jaeger на `127.0.0.1:16686`, `~/lab-otel/collector.yaml` и `front.log`), Kafka из трёх узлов (`docker inspect` контейнеров `lab-kafka-*` и утилиты Kafka внутри kafka1 через `docker exec`: кворум, describe топиков и группы, настройки — без записи и сдвига смещений), Velero в kind (`kubectl get` по объектам Velero, PV и подам `shop`, `cat` одного файла в поде, права файлов ключей в `~/lab-velero`), VictoriaMetrics (`docker inspect` контейнеров `lab-vm-*`, запросы GET к VictoriaMetrics, vmagent и vmalert на `127.0.0.1:8428`, `8429`, `8880`, файлы в `~/lab-vm`), Kyverno в kind (`kubectl get` по политикам, исключениям, отчётам, подам и NetworkPolicy, `kyverno test` по файлам в `~/lab-kyverno/tests`), ClickHouse из двух реплик с Keeper (запросы GET к `127.0.0.1:8123` — они всегда только для чтения; пароль default читается из `~/lab-ch/.env` и передаётся curl через stdin, `count-before.txt`), Istio в kind (`kubectl get` по объектам Istio, Gateway API и подам, `istioctl analyze`, запросы к сервису `echo` через `kubectl exec` из уже созданных подов), Redis с Sentinel (`PING`, `INFO`, `CONFIG GET` и `SENTINEL` через `docker compose exec`, `redis-check-rdb` для бэкапа, файлы в `~/lab-redis`), RabbitMQ из трёх узлов (запросы GET к HTTP API на `127.0.0.1:15672`; пароль admin читается из `~/lab-rmq/.env` и передаётся curl через stdin, `definitions.json` — права и содержимое), Garage из трёх узлов (`garage status`, `layout show`, `bucket info` и `block list-errors` через `docker compose exec`, `/health` и `/metrics` на `127.0.0.1:3903`, чтение `big.bin` ключом reader; файлы в `~/lab-garage`), pgBackRest (через `sudo -u postgres`: `pgbackrest info`, `SELECT` и `SHOW` в кластерах lab и drill, права `/etc/pgbackrest/pgbackrest.conf`; файлы в `~/lab-pgbackrest`), Cilium (`kubectl get`, `cilium-dbg endpoint get` в агенте, запросы `curl` из подов front и batch к сервисам стенда; файлы в `~/lab-cilium`), External Secrets с OpenBao (`kubectl get` и `auth can-i`, `bao status`, сравнение хешей секрета, сами значения не печатаются; файлы в `~/lab-eso`), SonarQube (запросы GET к API на `127.0.0.1:9000`; пароль admin читается из `~/lab-sonar/.env` и передаётся curl через stdin; файлы в `~/lab-sonar`) и Molecule (версии пакетов, файлы роли и журнал `ci.log` в `~/lab-molecule`, `docker ps`) |
| `projects/<проект>/` | проекты в портфолио: задание (`README.md`), заготовка (`starter/`) и проверка (`check.sh`) |
| `lib/common.sh` | общие функции проверок и формула кода |
| `lib/breaking.sh` | общие функции поломок: файл-метка, подтверждение, отметка для проверки |
| `apps/shop-api` | учебный сервис итогового проекта (Flask, тесты, Dockerfile) |
| `apps/notes-api` | учебный сервис проекта 2 (Go, тесты, без внешних зависимостей) |
| `tests/` | самопроверка репозитория: `shellcheck` и векторы кода |

## Как проверить практику

1. Один раз склонируйте репозиторий:

   ```bash
   git clone https://github.com/astraart/devops-path-labs ~/devops-path-labs
   ```

2. Откройте практику в приложении: там показано четырёхзначное число.
3. Запустите проверку с этим числом:

   ```bash
   cd ~/devops-path-labs && ./labs/real.start/check.sh 1234
   ```

4. Введите полученный код в приложение. Оно покажет, какие проверки прошли. Пункты, которые скрипт проверить не может (веб-интерфейс GitHub, консоль облака), отметьте вручную.

Проверки, которым нужен root (журналы, LVM, crontab root, `sshd -T`), помечаются «?». Повторите запуск через `sudo`.

## Что делают и чего не делают скрипты

- `check.sh` **только читает** состояние: файлы, службы, порты, вывод команд. Ничего не создаёт, не меняет и не удаляет.
- В сеть скрипты не ходят, кроме запросов к `localhost` и к своему кластеру kind. Ничего не скачивают.
- `sudo` нужен только там, где без root не прочитать.
- В каждом скрипте `set -euo pipefail`, `shellcheck` проходит без замечаний.
- Код — обратная связь, а не защита от обмана: он собирается из SHA-256 от названия практики и числа с экрана, без секретов.
- `projects/*/starter` — заготовки ваших проектов, а не скрипты проверки. Их `install.sh` меняет систему (ставит скрипты и юниты systemd), поэтому запускайте его только на учебной машине и только после того, как прочитали.

## Учебные поломки

У практик ступени «Почини сломанное» (`labs/*-fix`) есть `break.sh`: он ломает машину известным способом, а `check.sh` подтверждает починку. В отличие от проверок, поломка **меняет систему**, поэтому:

- работает только на машине с файлом-меткой `/etc/devops-path-lab` — её создают в практике «Своя лаборатория»;
- требует `sudo` и перед изменениями печатает, что именно сломает и как это вернуть, — без ответа `yes` ничего не меняет;
- ничего не скачивает: для поломки Docker базовый образ должен быть уже на машине;
- меняет только своё и помечает это: каталоги `/opt/lab-*`, `/var/log/lab-app`, `~/git-fix`, `~/ci-fix`, сервисы и сайты nginx `lab-*`, таблицу nftables `lab_guard`, роль и базу PostgreSQL `labapp`/`labfix`, строки с пометкой `devops-path-lab` в `/etc/hosts` и `pg_hba.conf`; оставляет отметку в `/var/lib/devops-path-lab/`.

```bash
cd ~/devops-path-labs && git pull && sudo ./labs/real.linux-system-fix/break.sh
```

Команды уборки — в самом скрипте и в приложении, на экране практики.

## Самопроверка

```bash
tests/run-all.sh
```

## Лицензия

MIT, см. [LICENSE](LICENSE).
