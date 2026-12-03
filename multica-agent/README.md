# multica-agent

Отдельный headless runtime для Multica. Существующий compose-стек Multica не используется и не изменяется: демон ходит на backend напрямую через `MULTICA_SERVER_URL`, минуя caddy/authentik.

## Состав

- `multica` CLI v0.11.1, foreground-команда демона: `multica daemon start --foreground` (отдельной подкоманды `daemon run` в v0.11.1 нет).
- `opencode-ai` v1.19.6 с provider `litellm/qwen-coder`.
- LiteLLM proxy слушает `0.0.0.0:4000` внутри контейнера и публикуется только на loopback хоста как `127.0.0.1:4000`.
- PostgreSQL 16 для LiteLLM в сервисе `litellm-db`; порт PostgreSQL наружу не публикуется, данные лежат в volume `multica-litellm-pgdata`.
- Всё состояние агента (`~/.multica`, `~/.config/opencode`, `~/multica_workspaces`, git credentials) лежит в volume `multica-agent-home`, смонтированном в `/home/agent`.

## Настройка

```bash
cd multica-agent
cp .env.example .env
$EDITOR .env
```

Сгенерировать ключи и пароли:

```bash
printf 'sk-%s\n' "$(openssl rand -hex 32)"  # LITELLM_MASTER_KEY
printf 'sk-%s\n' "$(openssl rand -hex 32)"  # LITELLM_SALT_KEY
openssl rand -hex 32                         # POSTGRES_PASSWORD
openssl rand -hex 24                         # UI_PASSWORD, опционально
```

`POSTGRES_PASSWORD` обязателен: compose подставляет его и в PostgreSQL, и в `DATABASE_URL=postgresql://litellm:<password>@litellm-db:5432/litellm` для LiteLLM. Используйте hex-пароль из команды выше: он не содержит символы, которые нужно URL-encode в `DATABASE_URL`.

`LITELLM_SALT_KEY` обязателен и используется для шифрования моделей/credentials в PostgreSQL. Сгенерируйте его один раз и не ротируйте после сохранения моделей: при смене значения LiteLLM не сможет расшифровать сохранённые настройки. Это отдельный ключ, поэтому ротация `LITELLM_MASTER_KEY` через `.env` и restart контейнера не ломает сохранённые модели. Не используйте `/key/regenerate` для ротации master key в LiteLLM 1.111.1: этот upstream endpoint перешифровывает часть данных новым master key вместо `LITELLM_SALT_KEY`, после чего они могут стать нечитаемыми.

`UI_USERNAME`/`UI_PASSWORD` опциональны и читаются LiteLLM из environment, а не из `config.yaml`. Если `UI_PASSWORD` пустой, entrypoint удаляет переменную и вход во встроенную Admin UI работает с логином `admin` и паролем `LITELLM_MASTER_KEY`. Основной внешний вход в Admin UI всё равно должен проходить через authentik.

## Авторизация демона

Headless-вариант без входа на хосте: создайте в UI Multica personal access token для отдельного scoped bot-аккаунта и укажите его в `.env` как `MULTICA_TOKEN`. При первом запуске entrypoint проверит сохранённую сессию в volume; если её нет или сервер отвечает, что token недействителен, он выполнит `multica login --token` и сохранит token в `~/.multica/config.json` внутри `multica-agent-home`. После успешного первого запуска `MULTICA_TOKEN` можно удалить из `.env` — сохранённая сессия продолжит использоваться.

Fallback с браузером на хосте, если token создать нельзя:

```bash
multica setup self-host \
  --server-url http://localhost:8080 \
  --app-url https://multica.aboba.team
multica daemon stop || true
./scripts/import-multica-auth.sh ~/.multica
```

Скрипт копирует весь каталог `~/.multica` в `multica-agent-home:/home/agent/.multica`, удаляет stale `daemon.pid`/`daemon.port` и выставляет владельца UID 1000.

## Запуск и проверка

```bash
docker compose up -d --build
docker compose logs -f agent
```

Проверки с хоста и внутри контейнера:

```bash
source .env
curl -sf -H "Authorization: Bearer $LITELLM_MASTER_KEY" http://127.0.0.1:4000/v1/models
docker compose exec agent multica daemon status
docker compose exec agent multica auth status
docker compose exec agent opencode models litellm
docker compose exec agent curl -sf http://127.0.0.1:4000/health/liveliness
```

При первом запуске LiteLLM применяет миграции в PostgreSQL; ход миграций виден в `docker compose logs agent`. Ожидаемо: LiteLLM healthy, демон подключился к backend, машина появилась в UI Multica, при создании агента доступен runtime `opencode`, а рабочие каталоги создаются как `/home/agent/multica_workspaces/<ws>/<task>/workdir` внутри volume.

## Публикация LiteLLM через Caddy

Готовый блок Caddyfile для `app.aboba.team` (caddy работает с `network_mode: host`, authentik outpost доступен на `127.0.0.1:9000`):

```caddy
app.aboba.team {
    route {
        reverse_proxy /outpost.goauthentik.io/* http://127.0.0.1:9000

        @api path /v1/* /chat/completions /completions /models /model/* /key/* /spend/* /user/*
        handle @api {
            reverse_proxy 127.0.0.1:4000
        }

        forward_auth http://127.0.0.1:9000 {
            uri /outpost.goauthentik.io/auth/caddy
            copy_headers X-Authentik-Username X-Authentik-Groups X-Authentik-Email X-Authentik-Name X-Authentik-Uid
            trusted_proxies private_ranges
            header_up -Connection
        }

        handle {
            reverse_proxy 127.0.0.1:4000
        }
    }
}
```

Логика маршрутизации:

- API-пути идут напрямую в LiteLLM без redirect в authentik, потому что клиенты API используют `Authorization: Bearer <litellm-key>`; это не отключает авторизацию — ключ проверяет сам LiteLLM.
- Всё остальное, включая `/ui`, `/health*` и корень, проходит `forward_auth` в authentik и только затем проксируется в LiteLLM; для мониторинга используйте прямой host-loopback `http://127.0.0.1:4000/health/liveliness`, а не публичный домен.
- Запросы `/outpost.goauthentik.io/*` должны идти напрямую в outpost, иначе callback/healthcheck authentik не пройдёт проверку.

Внешние пользователи не должны получать `LITELLM_MASTER_KEY`. Администратор создаёт им virtual keys в Admin UI через `/key/generate` (или через API с master key). Пример настройки `opencode.json` внешнего пользователя:

```json
{
  "model": "litellm/qwen-coder",
  "provider": {
    "litellm": {
      "npm": "@ai-sdk/openai-compatible",
      "name": "LiteLLM",
      "options": {
        "baseURL": "https://app.aboba.team/v1",
        "apiKey": "sk-virtual-key"
      },
      "models": {
        "qwen-coder": {
          "name": "Qwen Coder"
        }
      }
    }
  }
}
```

Проверки после настройки caddy/authentik:

```bash
curl -sf -H "Authorization: Bearer $LITELLM_MASTER_KEY" https://app.aboba.team/v1/models
```

`https://app.aboba.team/v1/models` с Bearer-ключом должен отвечать без authentik-редиректа; `https://app.aboba.team/ui` должно открывать Admin UI только после входа в authentik. После authentik дополнительно действует локальный вход LiteLLM: `admin` + `UI_PASSWORD`, либо `admin` + `LITELLM_MASTER_KEY`, если `UI_PASSWORD` не задан.

## Управление моделями

`store_model_in_db: true` включён, поэтому новые модели можно добавлять через LiteLLM Admin UI без пересоздания контейнера и без рестарта. `model_list` в `litellm/config.yaml` остаётся начальным списком моделей и содержит `qwen-coder`; после изменения файла нужен rebuild/restart контейнера.

Добавление модели в LiteLLM не делает её автоматически видимой в Multica. Multica показывает модели из конфигурации opencode, поэтому новую модель нужно добавить в оба места:

1. В LiteLLM — через Admin UI или в `model_list` файла `litellm/config.yaml`.
2. В opencode — в `models` provider `litellm` в `/home/agent/.config/opencode/opencode.json` внутри volume `multica-agent-home` (шаблон для нового volume лежит в `opencode.json` репозитория).

## Модель доверия

Runtime не является security boundary для кода задач: команды, которые запускает OpenCode, выполняются тем же пользователем `agent` и технически могут прочитать файлы в `/home/agent` и environment других процессов контейнера, включая импортированные credentials Multica, git credential store и ключи LiteLLM/ProxyAPI. Поэтому на этом runtime следует выполнять только задачи и репозитории, которым вы доверяете.

Обязательное снижение риска:

- используйте отдельный scoped `FORGEJO_TOKEN` для bot-аккаунта: только нужные репозитории, только необходимые read/write права, без admin/org/delete permissions и желательно с expiry;
- используйте для демона отдельный аккаунт Multica с минимально необходимым доступом к workspace;
- не используйте на этой машине токены человека-администратора и не запускайте недоверенные репозитории/задачи;
- ротируйте `FORGEJO_TOKEN`, `PROXYAPI_KEY` и `LITELLM_MASTER_KEY`; при компрометации сначала отзовите/перевыпустите Multica token и `FORGEJO_TOKEN` на их серверах, затем пересоздайте volume `multica-agent-home` — удаление volume стирает только локальную копию, но не отзывает уже скопированные токены.

## Сеть

Контейнер `agent` работает в bridge-сети compose: это нужно для DNS-имени `litellm-db` и публикации LiteLLM только на `127.0.0.1:4000` хоста. Compose создаёт для этой сети фиксированный subnet `172.29.231.0/24` (можно переопределить `MULTICA_AGENT_SUBNET`, если он занят) и поднимает дополнительный host-network TCP proxy `multica-backend-proxy`. Proxy слушает только bridge-gateway `172.29.231.1:18080` и пересылает трафик в host-loopback `127.0.0.1:8080`, поэтому backend Multica может оставаться доступным только локально на сервере, без публикации на внешнем интерфейсе. `MULTICA_SERVER_URL` по умолчанию — `http://host.docker.internal:18080`; старые значения `127.0.0.1:8080`, `localhost:8080` и `host.docker.internal:8080` entrypoint автоматически переписывает на этот proxy; при переопределении `MULTICA_BACKEND_PROXY_PORT` entrypoint также подставляет новый порт вместо порта по умолчанию `18080`. Если backend Multica слушает не `127.0.0.1:8080`, переопределите `MULTICA_BACKEND_LOOPBACK_HOST`/`MULTICA_BACKEND_LOOPBACK_PORT`; при конфликте subnet также синхронно переопределите `MULTICA_AGENT_GATEWAY`. Через caddy/authentik демон ходить не должен.
