# multica-agent

Отдельный headless runtime для Multica. Существующий compose-стек Multica не используется и не изменяется: демон ходит на backend напрямую через `MULTICA_SERVER_URL`, минуя caddy/authentik.

## Состав

- `multica` CLI v0.11.1, foreground-команда демона: `multica daemon start --foreground` (отдельной подкоманды `daemon run` в v0.11.1 нет).
- `opencode-ai` v1.19.6 с provider `litellm/qwen-coder`.
- LiteLLM proxy на `127.0.0.1:4000` внутри контейнера; наружу порты не публикуются.
- Всё состояние (`~/.multica`, `~/.config/opencode`, `~/multica_workspaces`, git credentials) лежит в volume `multica-agent-home`, смонтированном в `/home/agent`.

## Настройка

```bash
cd multica-agent
cp .env.example .env
$EDITOR .env
```

Сгенерировать `LITELLM_MASTER_KEY`:

```bash
printf 'sk-%s\n' "$(openssl rand -hex 32)"
```

## Первичная авторизация демона

На хосте, один раз:

```bash
multica setup self-host \
  --server-url http://localhost:8080 \
  --app-url https://multica.aboba.team
```

Пройти логин в браузере. CLI пишет конфиг и токен в `~/.multica`. Если `multica setup` запустил локальный демон на хосте, остановите его, чтобы не было двух runtime с одним состоянием:

```bash
multica daemon stop || true
```

Скопировать авторизованное состояние в volume:

```bash
./scripts/import-multica-auth.sh ~/.multica
```

Скрипт копирует весь каталог `~/.multica` в `multica-agent-home:/home/agent/.multica`, удаляет stale `daemon.pid`/`daemon.port` и выставляет владельца UID 1000.

## Запуск

```bash
docker compose up -d --build
docker compose logs -f
```

Проверки внутри контейнера:

```bash
docker compose exec agent multica daemon status
docker compose exec agent multica auth status
docker compose exec agent opencode models litellm
docker compose exec agent curl -sf http://127.0.0.1:4000/health/liveliness
```

Ожидаемо: LiteLLM healthy, демон подключился к backend, машина появилась в UI Multica, при создании агента доступен runtime `opencode`, а рабочие каталоги создаются как `/home/agent/multica_workspaces/<ws>/<task>/workdir` внутри volume.

## Модель доверия

Runtime не является security boundary для кода задач: команды, которые запускает OpenCode, выполняются тем же пользователем `agent` и технически могут прочитать файлы в `/home/agent` и environment других процессов контейнера, включая импортированные credentials Multica, git credential store и ключи LiteLLM/ProxyAPI. Поэтому на этом runtime следует выполнять только задачи и репозитории, которым вы доверяете.

Обязательное снижение риска:

- используйте отдельный scoped `FORGEJO_TOKEN` для bot-аккаунта: только нужные репозитории, только необходимые read/write права, без admin/org/delete permissions и желательно с expiry;
- используйте для демона отдельный аккаунт Multica с минимально необходимым доступом к workspace;
- не используйте на этой машине токены человека-администратора и не запускайте недоверенные репозитории/задачи;
- ротируйте `FORGEJO_TOKEN`, `PROXYAPI_KEY` и `LITELLM_MASTER_KEY`; при компрометации сначала отзовите/перевыпустите Multica token и `FORGEJO_TOKEN` на их серверах, затем пересоздайте volume `multica-agent-home` — удаление volume стирает только локальную копию, но не отзывает уже скопированные токены.

## Сеть

`host.docker.internal:host-gateway` уже добавлен. Если backend действительно слушает только host-loopback `127.0.0.1:8080` (а не опубликован Docker'ом так, чтобы принимать трафик с bridge-gateway), Linux-контейнер не сможет до него достучаться через `host.docker.internal` — это ограничение loopback-интерфейса хоста. В таком случае backend нужно опубликовать на адресе, доступном с docker bridge, либо поднять host-side TCP proxy на этот же loopback backend. Через caddy/authentik демон ходить не должен.
