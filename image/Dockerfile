# syntax=docker/dockerfile:1
# Built by scripts/build.sh, which gives the "api" and "frontend" sources.

FROM oven/bun:1.4.5@sha256:3aa040e5445efa09d75bb428a64ba50db13e2b3ac9b6b0c7f145615f62b2ee18 AS bun

FROM node:26-trixie-slim@sha256:a74d637856659a6f5bb7e8e815a0c9c0be1901711ae0d0279c1e8a53e8d0c27e AS node

FROM node AS builder
COPY --from=bun /usr/local/bin/bun /usr/local/bin/bun
WORKDIR /src

FROM builder AS frontend
COPY --from=frontend-source package.json bun.lock ./
RUN bun install --frozen-lockfile
COPY --from=frontend-source . .
RUN bun run build

FROM builder AS api
COPY --from=api-source package.json bun.lock ./
RUN bun install --frozen-lockfile
COPY --from=api-source . .
# The tests are compiled with the rest, and their sources are public
RUN bun run build && rm -rf build/tests && find build -name '*.map' -delete

FROM builder AS dependencies
COPY --from=api-source package.json bun.lock ./
RUN bun install --frozen-lockfile --production

FROM node
ARG APP_VERSION
LABEL org.opencontainers.image.title="Gadia" \
  org.opencontainers.image.version="$APP_VERSION" \
  org.opencontainers.image.source="https://github.com/GadiaApp/gadia-deploy" \
  org.opencontainers.image.licenses="AGPL-3.0-only"
ENV NODE_ENV=production \
  HOST=0.0.0.0 \
  PORT=3333 \
  TZ=Europe/Paris \
  LOG_LEVEL=info \
  DB_PORT=5432 \
  LIMITER_STORE=database \
  STORAGE_DISK=local \
  STORAGE_PATH=/data/files \
  APP_VERSION=$APP_VERSION

# Never used here, and with their own security flaws
RUN rm -rf /usr/local/lib/node_modules /opt/yarn-* \
  /usr/local/bin/npm /usr/local/bin/npx /usr/local/bin/corepack /usr/local/bin/yarn /usr/local/bin/yarnpkg

# A new volume takes the owner of this folder
RUN install -d -o node -g node /data /data/files
WORKDIR /app
COPY --from=dependencies /src/node_modules ./node_modules
COPY --from=api /src/build ./
COPY --from=api-source LICENSE ./
COPY --from=frontend /src/dist/gadia/browser ./public
COPY --from=frontend /src/dist/gadia/3rdpartylicenses.txt ./public/licenses.txt
# The command and its files belong to this version: "gadia update" takes them here
COPY --from=deploy-source cli /usr/local/share/gadia/cli
COPY --from=deploy-source compose /usr/local/share/gadia/compose
COPY --from=deploy-source systemd /usr/local/share/gadia/systemd
COPY keys.mjs /usr/local/lib/gadia/
COPY --chmod=755 entrypoint.sh /usr/local/bin/gadia-entrypoint

# The exact sources, as the licence asks. At the end, to keep the cache.
ARG DEPLOY_REVISION
ARG API_REVISION
ARG FRONTEND_REVISION
LABEL org.opencontainers.image.revision="$DEPLOY_REVISION" \
  net.gadia.api.revision="$API_REVISION" \
  net.gadia.frontend.revision="$FRONTEND_REVISION"

USER node
VOLUME /data
EXPOSE 3333
ENTRYPOINT ["gadia-entrypoint"]
CMD ["web"]
