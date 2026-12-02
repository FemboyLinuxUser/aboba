# aboba
aboba prikoly

IMAGE                                       COMMAND                  CREATED          STATUS                 PORTS                                                             NAMES
caddy:2-alpine                              "caddy run --config …"   16 minutes ago   Up 16 minutes                                                                            workspace-caddy
codeberg.org/forgejo/forgejo:15             "/usr/bin/entrypoint…"   38 minutes ago   Up 38 minutes          0.0.0.0:222->22/tcp, [::]:222->22/tcp, 127.0.0.1:3001->3000/tcp   forgejo
ghcr.io/goauthentik/server:2026.8.7         "dumb-init -- ak ser…"   6 hours ago      Up 6 hours (healthy)   127.0.0.1:9000->9000/tcp, 127.0.0.1:9443->9443/tcp                authentik-server-1
ghcr.io/goauthentik/server:2026.8.7         "dumb-init -- ak wor…"   6 hours ago      Up 6 hours (healthy)                                                                     authentik-worker-1
postgres:16-alpine                          "docker-entrypoint.s…"   6 hours ago      Up 6 hours (healthy)   5432/tcp                                                          authentik-postgresql-1
ghcr.io/multica-ai/multica-web:latest       "docker-entrypoint.s…"   9 days ago       Up 6 days              127.0.0.1:3000->3000/tcp                                          multica-frontend-1
ghcr.io/multica-ai/multica-backend:latest   "./entrypoint.sh"        9 days ago       Up 6 days              127.0.0.1:8080->8080/tcp                                          multica-backend-1
pgvector/pgvector:pg17                      "docker-entrypoint.s…"   9 days ago       Up 6 days (healthy)    5432/tcp                                                          multica-postgres-1
