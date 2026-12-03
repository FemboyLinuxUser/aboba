# aboba

Инфраструктурный репозиторий для сервера с self-hosted Multica.

Сейчас здесь лежит один проект:

- [`multica-agent/`](multica-agent/) — headless Docker-контейнер с Multica daemon, OpenCode и LiteLLM. Он подключается к backend Multica напрямую и выполняет coding-задачи внутри Docker volume.

## Архитектура сервера

Основной compose-стек Multica развёрнут на сервере отдельно и этим репозиторием не управляется:

- Multica backend и frontend работают на сервере; backend доступен локально на `127.0.0.1:8080`.
- PostgreSQL используется backend'ом Multica.
- Caddy принимает внешний HTTPS-трафик и использует authentik forward-auth для пользовательского доступа.
- Forgejo используется как git-сервер для репозиториев, с которыми работают агенты.
- `multica-agent` не ходит через Caddy/authentik: демон подключается к backend напрямую по `MULTICA_SERVER_URL` и авторизуется отдельным bot-аккаунтом.
- Внутри контейнера агента LiteLLM работает только на `127.0.0.1:4000` и проксирует запросы OpenCode к upstream LLM API.
- Состояние агента, credentials и workspaces хранятся в Docker volume `multica-agent-home`.

## Быстрый старт

Настройка и запуск headless-агента описаны в [`multica-agent/README.md`](multica-agent/README.md). Кратко:

```bash
cd multica-agent
cp .env.example .env
$EDITOR .env
docker compose up -d --build
docker compose logs -f
```

Для первой авторизации достаточно указать scoped `MULTICA_TOKEN` в `.env`; контейнер сам выполнит login и сохранит сессию в volume.

## Важно

`multica-agent` выполняет код задач тем же пользователем, у которого есть доступ к credentials runtime. Используйте только доверенные репозитории и scoped-токены с минимально необходимыми правами. Подробности — в разделе «Модель доверия» в [`multica-agent/README.md`](multica-agent/README.md#модель-доверия).
