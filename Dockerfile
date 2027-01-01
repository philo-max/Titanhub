FROM node:22-bookworm-slim

WORKDIR /app
# Keep the pnpm version in sync with package.json, rather than resolving latest.
RUN npm install -g pnpm@9.0.0

# Copy workspace manifests so frozen-lockfile validation sees the same importers.
COPY pnpm-lock.yaml pnpm-workspace.yaml package.json .npmrc ./
COPY apps/web/package.json ./apps/web/
COPY apps/desktop/package.json ./apps/desktop/
COPY packages/plugin-types/package.json ./packages/plugin-types/
COPY packages/theme/package.json ./packages/theme/
COPY packages/plugin-adapter/package.json ./packages/plugin-adapter/
COPY server/package.json ./server/
RUN pnpm --filter titanhub-monorepo --filter titanhub-server... install --frozen-lockfile

COPY packages/plugin-types/ ./packages/plugin-types/
COPY packages/plugin-adapter/ ./packages/plugin-adapter/
COPY server/ ./server/
RUN pnpm --filter @titanhub/plugin-types build \
    && pnpm --filter @titanhub/plugin-adapter build \
    && pnpm --filter titanhub-server build

# Server-side sniffing needs both Chromium and its OS dependencies.
ENV PLAYWRIGHT_BROWSERS_PATH=/opt/playwright
RUN pnpm --filter titanhub-server exec playwright install --with-deps chromium \
    && chmod -R a+rX /opt/playwright \
    && rm -rf /var/lib/apt/lists/*

ENV HOST=0.0.0.0 PORT=3001 NODE_ENV=production
EXPOSE 3001
USER node
# Migrations must succeed before starting the HTTP server.
ENTRYPOINT ["sh", "/app/server/scripts/docker-entrypoint.sh"]
