# Development and Operations Guide

## Configuration

Copy `.env.example` to `.env`. The defaults are safe only for a local workstation.

Important settings:

| Variable | Meaning |
|---|---|
| `*_PORT` | Localhost-only published ports; change them when another tool owns a default |
| `POSTGRES_*` | Local database name and credentials |
| `PGBOUNCER_*` | PgBouncer client limit, server pool size and PostgreSQL connection cap |
| `APP_DB_MAX_POOL_SIZE` | Npgsql client-side pool size per API/worker instance |
| `KAFKA_CLUSTER_ID` | Stable KRaft cluster ID for the local volume |
| `GRAFANA_ADMIN_*` | Local Grafana login |
| `PAYMENT_FAILURE_RATE` | Simulated rejection probability from `0` to `1` |
| `LOG_LEVEL` | Application structured-log level |

## Start and verify

```bash
cp .env.example .env
make config
make up
make status
make smoke
```

The first start can take several minutes while images are downloaded and built. Kafka topic initialization and PostgreSQL schema initialization are one-shot containers and should exit successfully.

The API and worker target .NET 10. Install a .NET 10 SDK to build them outside Docker; `global.json` accepts the latest installed .NET 10 feature band. The frontend uses Next.js 16 and requires Node.js 20.9 or newer. Docker supplies both runtimes.

Build or run the frontend locally:

```bash
cd apps/frontend
npm ci
API_INTERNAL_URL=http://127.0.0.1:3008 npm run dev
```

The production frontend image uses Next.js standalone output and proxies browser `/api/*` calls to `API_INTERNAL_URL` at runtime.

## Build the .NET backend

```bash
dotnet restore OrderFlow.sln
dotnet build OrderFlow.sln -c Release --no-restore
```

Run services directly while PostgreSQL, Kafka, and the collector are available. Set the OTLP endpoint to the collector's published HTTP port (`4328` by default):

```bash
export OTEL_EXPORTER_OTLP_ENDPOINT=http://localhost:4328
export OTEL_EXPORTER_OTLP_PROTOCOL=http/protobuf
dotnet run --project apps/api
dotnet run --project apps/worker
```

The environment-variable contract is the same in Docker and local execution. The application defaults connect to PgBouncer on `6438` and Kafka on `29098`; Compose injects the internal container addresses.

## Debugging commands

```bash
docker compose logs -f api worker
docker compose logs kafka kafka-init
docker compose exec postgres psql -U orderflow -d orderflow
# PgBouncer admin console: SHOW POOLS; SHOW STATS; SHOW CLIENTS;
make pgbouncer         # interactive console
make pgbouncer-stats   # one-shot pools, stats and PostgreSQL backend count
docker compose exec kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server kafka:9092 --list
docker compose exec kafka /opt/kafka/bin/kafka-consumer-groups.sh \
  --bootstrap-server kafka:9092 --group orderflow-worker --describe
dotnet-counters monitor --name OrderFlow.Api
dotnet-trace collect --name OrderFlow.Worker
```

## Container dashboard (Portainer)

Portainer runs at <https://localhost:9448>. It shows every container's status, logs, resource use and a console, and can start, stop or restart them.

- **First start:** open it within 5 minutes. Paste the setup token from `docker compose logs portainer | grep setup_token | tail -1`, then create the admin user. If you miss the window, Portainer locks the setup page; run `docker compose restart portainer` and use the new token.
- **Certificate warning:** Portainer uses a self-signed HTTPS certificate, so the browser warns once. That is expected for a local tool.
- **Environment:** choose the local Docker environment. The OrderFlow containers are listed under the stack named `orderflow`.
- **Security:** Portainer mounts the Docker socket, which gives it full control of Docker on the machine. That is why it is published only on `127.0.0.1` and is switched off in production.

## Uptime monitoring (Uptime Kuma)

Uptime Kuma runs at <http://localhost:3010>. On first visit it asks for a database: choose **SQLite** (stored in the `uptime-kuma-data` volume; no extra server needed). Then create the admin user. Monitors are not created automatically; add them in the UI with **Add New Monitor**. It shares the Compose networks, so use the service names, not `localhost`:

| Monitor type | Name | URL or host |
|---|---|---|
| HTTP(s) | Frontend | `http://frontend:3000/health` |
| HTTP(s) | API | `http://api:3000/health/ready` |
| HTTP(s) | Worker | `http://worker:3001/health/ready` |
| HTTP(s) | Grafana | `http://grafana:3000/api/health` |
| HTTP(s) | Prometheus | `http://prometheus:9090/-/healthy` |
| TCP Port | PgBouncer | host `pgbouncer`, port `5432` |
| TCP Port | PostgreSQL | host `postgres`, port `5432` |
| TCP Port | Kafka | host `kafka`, port `9092` |

Monitors and history live in the `uptime-kuma-data` volume, so `make clean` removes them. Uptime Kuma can also send alerts (email, Telegram, Discord and others) under **Settings → Notifications**, and publish a status page.

## Upgrading PostgreSQL to a new major version

PostgreSQL data files only work with the major version that created them. The `postgresql-data` volume is mounted at `/var/lib/postgresql`, and PostgreSQL 18+ keeps each version in its own subfolder (`18/docker`). When Dependabot proposes a new major version, move the data with a dump and restore:

```bash
# 1. With the old version still running
docker compose exec -T postgres sh -c 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc' > orderflow.dump
# 2. Change the image tag, then start the new version (a fresh database is created)
docker compose up -d postgres
# 3. Replace the fresh database with the dump
docker compose exec -T postgres sh -c 'psql -U "$POSTGRES_USER" -d postgres -c "drop database \"$POSTGRES_DB\" with (force)" -c "create database \"$POSTGRES_DB\" owner \"$POSTGRES_USER\"" && pg_restore -U "$POSTGRES_USER" -d "$POSTGRES_DB" --no-owner' < orderflow.dump
docker compose restart pgbouncer api worker
```

If you only have demo data, `make clean && make up` is simpler.

## Resetting local data

This removes the project containers and Docker volumes, including local orders, Kafka records, and Grafana state:

```bash
make clean
```

Then run `make up` to rebuild a fresh environment.

## Connection pooling (PgBouncer)

The API and worker connect to PostgreSQL through PgBouncer in **transaction** pooling mode. A server connection is assigned to a client only for the length of one transaction, so many application connections share a small number of PostgreSQL backends.

There are two pools in the path:

1. Npgsql keeps up to `APP_DB_MAX_POOL_SIZE` client connections to PgBouncer per process.
2. PgBouncer keeps up to `PGBOUNCER_DEFAULT_POOL_SIZE` server connections to PostgreSQL (plus a small reserve), capped by `PGBOUNCER_MAX_DB_CONNECTIONS`.

`PGBOUNCER_MAX_CLIENT_CONN` must be greater than the sum of all application pools. `PGBOUNCER_MAX_DB_CONNECTIONS` must stay below PostgreSQL `max_connections` (100 by default).

Rules for database code under transaction pooling:

- Keep all statements that depend on session state inside one explicit transaction. Use `SET LOCAL`, not `SET`.
- Do not use `LISTEN`/`NOTIFY`, session-level advisory locks (`pg_advisory_lock`), `WITH HOLD` cursors or temporary tables that outlive a transaction.
- Keep transactions short. A transaction holds a PostgreSQL connection for its whole duration, including any non-database work done inside it.
- Npgsql must use `No Reset On Close=true`; PgBouncer does not run a reset query in transaction mode.
- Protocol-level prepared statements are supported (`max_prepared_statements = 200`), so Npgsql `Max Auto Prepare` can be enabled later if needed.

Schema migrations and admin tools that need session features should connect to PostgreSQL directly on `POSTGRES_PORT` (`5438`). PgBouncer metrics are scraped by Prometheus from `pgbouncer-exporter` and shown in the "PgBouncer connection pooling" row of the OrderFlow Overview dashboard, with `PgBouncerDown` and `PgBouncerClientsWaiting` alerts.

## Changing database schema

Files under `database/init` run only when PostgreSQL creates an empty data volume. During early development, add a numbered SQL file and recreate the local volume. When the application matures, introduce a dedicated migration tool instead of relying on initialization scripts.

## Adding Kafka events

1. Document the event and ownership in `docs/architecture.md`.
2. Add the topic to `docker/kafka/create-topics.sh`.
3. Use a versioned envelope and retain backward compatibility.
4. Add producer and consumer metrics.
5. Add duplicate-delivery and invalid-payload tests.
6. Define retry and DLQ behavior before deployment.

## Continuous integration

GitHub Actions runs two workflows on every pull request and push to `master`. Security also runs every Sunday at 22:00 WIB (15:00 UTC), so new advisories are caught when the code hasn't changed.

**CI** (`.github/workflows/ci.yml`)

| Job | What it checks | Fails when |
|---|---|---|
| Backend | Restore and Release build of `OrderFlow.sln`; NuGet advisory check | Build error or warning, or any vulnerable NuGet package |
| Frontend | `npm ci`, type check, `next build`, `npm audit` | Type/build error, or a high/critical advisory in production dependencies |
| Compose config | `docker compose config` with `.env.example` | Invalid Compose file |
| Image scan | Builds the api, worker and frontend images and scans them with Trivy | A **critical** vulnerability that has a fix. High findings are reported to the Security tab only |
| Smoke test | Starts frontend, api, worker and their dependencies, runs `scripts/smoke-test.mjs`, checks PgBouncer handled the transactions | An order does not reach a final status |

**Security** (`.github/workflows/security.yml`)

| Job | Tool | Fails when |
|---|---|---|
| CodeQL | Static analysis of C#, TypeScript and the workflows (`security-extended` queries) | Never; findings appear in the Security tab |
| Secret scan | gitleaks over the full git history | A secret is found |
| Config scan | Trivy misconfiguration checks for Dockerfiles and Compose | Never yet; review the findings, then make it a gate |
| Dependency review | Compares dependencies added by a pull request against GitHub advisories | A PR adds a dependency with a high/critical advisory |

Dependabot (`.github/dependabot.yml`) checks every Sunday at 22:00 WIB for NuGet, npm, Dockerfile and Compose images, and GitHub Actions. Each ecosystem gets at most two grouped PRs: one for minor and patch updates, one for major updates. Actions are pinned to commit SHAs, so a moved tag cannot change what runs in CI; Dependabot updates the SHAs.

If the image scan fails, read the Trivy table in the job log. Usually the fix is a newer base image or package version. If a finding does not apply, add its ID with a reason to a `.trivyignore` file.

## Production gaps

Before deploying outside a local learning environment:

- Use managed or clustered PostgreSQL and Kafka.
- Run PgBouncer with TLS on both sides and an `auth_query` user instead of a plain-text userlist, and run more than one instance.
- Move secrets to a secrets manager and rotate them.
- Enable authentication, authorization, encryption, and network controls.
- Build immutable versioned images in CI and scan/sign them.
- Use a real migration workflow and tested backups.
- Add Kafka/PostgreSQL/container exporters and capacity alerts (a PgBouncer exporter is already included).
- Define ownership, escalation paths, runbooks, and an incident process.
- Load-test SLOs and size retention/resource limits.
