# Deploying the standalone TitanHub API with Docker Compose

The Compose deployment supplies the PostgreSQL database and standalone API,
not the static download website or Electron/Android local-first clients.
Requires Docker Engine/Desktop with Compose v2 (`docker compose`).

## Fresh deployment

1. Copy `.env.example` to `.env`. Use two separate long random values for
   `POSTGRES_PASSWORD` and `JWT_SECRET` (e.g. `openssl rand -hex 32` twice).
   Ensure the file is private and never commit it. `ALLOWED_ORIGIN` should be
   the exact origin of the Web frontend, e.g. `http://localhost:3000`.
2. `docker compose up -d --build --wait`
3. `docker compose ps`
4. `curl --fail http://127.0.0.1:3001/api/health`

Both PostgreSQL and the API are published on **loopback only** by default.
`POSTGRES_PORT` and `TITANHUB_HOST_PORT` choose host ports; the API always
uses PostgreSQL's internal Compose hostname and port. No fixed password or
secret is embedded in the image. The entrypoint percent-encodes the raw DB
credentials consistently with PostgreSQL, runs the Drizzle migrations, and
starts the API only if migration succeeds. The server runs as the non-root
`node` user; the image includes Playwright Chromium and OS dependencies for
server-side sniffing.

For public hosting, put a separately configured HTTPS reverse proxy in front
of the API. Keep PostgreSQL private and set `ALLOWED_ORIGIN` for the actual
frontend. Do not expose port 5432 or simply bind everything to the public
interface. Operator administration must be provisioned before exposing
registration; see administrator setup documentation.

## Upgrade an existing Compose database

**Back up the existing PostgreSQL data before updating.** Keep the same
Compose project name, persistent `pgdata` volume and actual database
credentials. Updating `POSTGRES_PASSWORD` in `.env` does not change the
password in an existing PostgreSQL volume; change the database role password
using the operator's chosen maintenance process first if needed. If
migrations fail, inspect `docker compose logs server`, resolve the failure and
retry; do not delete the volume to hide a failed migration.

`docker compose down` stops the project without deleting the named volume.
Do not use `down --volumes` for real deployments. The release CI only uses
that option on a disposable database created for its smoke test.

## Local host development (database only)

You may instead start `docker compose up -d postgres` after filling `.env`,
then configure the host server's `DATABASE_URL` with the same username,
password and host port, percent-encoding special characters. Export
`DATABASE_URL`, `JWT_SECRET` and the intended `ALLOWED_ORIGIN` into the host
shell before invoking:

```sh
pnpm install --frozen-lockfile
pnpm --filter titanhub-server exec drizzle-kit migrate
pnpm dev
```

This path keeps the standalone API on the host rather than starting both
host and container API processes on port 3001.
