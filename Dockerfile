# syntax=docker/dockerfile:1

# ---- Stage 1: production dependencies only ----
FROM node:22.24.0-alpine3.24 AS deps
WORKDIR /app
COPY app/package.json app/package-lock.json ./
RUN npm ci --omit=dev --ignore-scripts

# ---- Stage 2: minimal runtime ----
FROM node:22.24.0-alpine3.24 AS runtime

ARG APP_VERSION=1.0.0
ARG GIT_REVISION=unknown

LABEL org.opencontainers.image.title="relaybeacon" \
      org.opencontainers.image.description="Observable webhook relay service for e-commerce-to-ERP events" \
      org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.revision="${GIT_REVISION}" \
      org.opencontainers.image.source="https://github.com/showrav13/relaybeacon"

ENV NODE_ENV=production \
    PORT=8080 \
    LOG_LEVEL=info \
    APP_ENV=production \
    APP_VERSION=${APP_VERSION}

# tini reaps zombies and forwards signals (SIGTERM) to Node.
# npm and corepack are build tools; the runtime image does not need them,
# so remove them to keep the image smaller and reduce its attack surface.
RUN apk add --no-cache tini=0.19.0-r3 \
    && addgroup -S appgroup \
    && adduser -S appuser -G appgroup \
    && rm -rf /usr/local/lib/node_modules/npm \
              /usr/local/lib/node_modules/corepack \
              /usr/local/bin/npm \
              /usr/local/bin/npx \
              /usr/local/bin/corepack

WORKDIR /app
COPY --from=deps /app/node_modules ./node_modules
COPY app/package.json ./
COPY app/src ./src

USER appuser
EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD ["node", "-e", "fetch('http://127.0.0.1:' + (process.env.PORT || 8080) + '/health').then(r => process.exit(r.ok ? 0 : 1)).catch(() => process.exit(1))"]

ENTRYPOINT ["/sbin/tini", "--"]
CMD ["node", "src/server.js"]
