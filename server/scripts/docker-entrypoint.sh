#!/bin/sh
set -eu

# Do not silently start a public deployment with development credentials.
if [ -z "${JWT_SECRET:-}" ] || [ "${#JWT_SECRET}" -lt 32 ] || [ "$JWT_SECRET" = 'YOUR_JWT_TOKEN_SECRET_HERE' ]; then
  echo 'Set JWT_SECRET to a strong random secret (at least 32 characters).' >&2
  exit 1
fi

# Compose passes the same raw password to Postgres and the API. Build the URI
# here with component encoding, so passwords containing %, @, :, /, #, etc.
# stay valid. An externally supplied URL remains supported for custom setups.
if [ -z "${DATABASE_URL:-}" ]; then
  : "${POSTGRES_PASSWORD:?Set POSTGRES_PASSWORD}"
  if [ "$POSTGRES_PASSWORD" = 'password123' ] || [ "$POSTGRES_PASSWORD" = 'YOUR_DATABASE_PASSWORD_HERE' ]; then
    echo 'Replace the example PostgreSQL password before running the server.' >&2
    exit 1
  fi
  DATABASE_URL=$(node -e 'const e = process.env; const c = encodeURIComponent; process.stdout.write(`postgresql://${c(e.POSTGRES_USER || "postgres")}:${c(e.POSTGRES_PASSWORD)}@${e.PGHOST || "postgres"}:${e.PGPORT || "5432"}/${c(e.POSTGRES_DB || "titanhub")}`);')
fi
export DATABASE_URL

cd /app
# `set -e` prevents the server from reporting ready after a failed migration.
pnpm --filter titanhub-server exec drizzle-kit migrate
cd /app/server
exec node dist/index.js
