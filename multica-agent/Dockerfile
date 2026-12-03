FROM node:20-bookworm

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        git \
        python3 \
        python3-pip \
    && rm -rf /var/lib/apt/lists/*

# 1.112.1 fails before provider calls in custom_logger_v2 on Python 3.11.
ARG LITELLM_VERSION=1.111.1
# prisma 0.13+ removed the prisma.builder module used by litellm 1.111.1
# (upstream issue BerriAI/litellm#54951), so keep the newest compatible line.
RUN pip3 install --break-system-packages "litellm[proxy]==${LITELLM_VERSION}" "prisma==0.12.0"

# The generated Prisma client and CLI are baked in because runtime downloads are
# brittle and /home/agent is a volume.
RUN schema="$(python3 -c 'from pathlib import Path; import litellm; print(Path(litellm.__file__).parent / "proxy/schema.prisma")')" \
    && HOME=/opt/prisma XDG_CACHE_HOME=/opt/prisma/.cache PRISMA_BINARY_CACHE_DIR=/opt/prisma/binaries npm_config_cache=/root/.npm \
        prisma generate --schema="$schema" \
    && chmod -R a+rX /opt/prisma

ENV PRISMA_BINARY_CACHE_DIR=/opt/prisma/binaries \
    PRISMA_CLI_PATH=/opt/prisma/binaries/node_modules/.bin/prisma \
    PRISMA_CLI_QUERY_ENGINE_TYPE=binary \
    PRISMA_SKIP_POSTINSTALL_GENERATE=1 \
    PRISMA_HIDE_UPDATE_MESSAGE=1 \
    PRISMA_OFFLINE_MODE=true

ARG MULTICA_VERSION=0.11.1
ARG TARGETARCH=amd64
RUN tmpdir="$(mktemp -d)" \
    && curl -fL "https://github.com/multica-ai/multica/releases/download/v${MULTICA_VERSION}/multica-cli-${MULTICA_VERSION}-linux-${TARGETARCH}.tar.gz" -o "${tmpdir}/multica.tar.gz" \
    && tar -xzf "${tmpdir}/multica.tar.gz" -C "${tmpdir}" multica \
    && install -m 0755 "${tmpdir}/multica" /usr/local/bin/multica \
    && rm -rf "${tmpdir}"

ARG OPENCODE_VERSION=1.19.6
RUN npm install -g "opencode-ai@${OPENCODE_VERSION}" \
    && npm cache clean --force

RUN userdel node \
    && useradd --create-home --uid 1000 --shell /bin/bash agent \
    && mkdir -p /home/agent/.config/opencode /home/agent/.multica /home/agent/multica_workspaces

WORKDIR /app
COPY litellm/config.yaml /app/litellm/config.yaml
COPY entrypoint.sh /app/entrypoint.sh
COPY scripts/host_loopback_proxy.py /app/scripts/host_loopback_proxy.py
COPY opencode.json /app/opencode.default.json
COPY --chown=agent:agent opencode.json /home/agent/.config/opencode/opencode.json

RUN chmod 0755 /app/entrypoint.sh \
    && chown -R agent:agent /home/agent /app

USER agent
ENV HOME=/home/agent

ENTRYPOINT ["/app/entrypoint.sh"]
