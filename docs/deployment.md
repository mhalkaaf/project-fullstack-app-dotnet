# Deploying to a VPS

This guide deploys the whole OrderFlow stack to one Linux server with Docker Compose. It was written for **Oracle Cloud Always Free (Ampere A1, arm64)**, but any Ubuntu 24.04 VPS with 4 GB+ RAM works, on ARM or Intel.

```text
Internet ──443──> Caddy (HTTPS) ──> Next.js frontend ──/api──> .NET API ──> PgBouncer ──> PostgreSQL
                                                                   │
            Everything else (Grafana, Prometheus, Kafka UI, Postgres) is bound to 127.0.0.1
            and reached from your laptop through an SSH tunnel.
```

## Files

| File | Purpose |
|---|---|
| `compose.prod.yaml` | Production overrides: Caddy, required passwords, memory limits, Prometheus retention |
| `deploy/caddy/Caddyfile` | HTTPS reverse proxy with automatic Let's Encrypt certificates and security headers |
| `.env.production.example` | Template for the server's `.env.production` (never committed) |
| `deploy/server-setup.sh` | One-time server setup: Docker, firewall, automatic security updates |
| `deploy/backup-postgres.sh` | Compressed PostgreSQL dump with 7-day retention |

## 1. Create the server (Oracle Cloud)

1. Sign up at <https://www.oracle.com/cloud/free/>. **Choose your home region carefully: it cannot be changed, and Always Free instances only run there.** A card is needed for identity verification.
2. **Compute → Instances → Create instance**:
   - Image: **Canonical Ubuntu 24.04** (not "Minimal").
   - Shape: **Ampere → VM.Standard.A1.Flex**, 2 OCPU, 12 GB memory (the Always Free allowance).
   - Add your SSH public key.
   - Boot volume: 50–100 GB (200 GB total is free).
3. If you get **"Out of host capacity"**, try another availability domain or retry later. Free ARM capacity is often exhausted in popular regions.
4. **Networking → Virtual cloud networks → your VCN → Security List → Add Ingress Rules** (source `0.0.0.0/0`):
   - TCP 80
   - TCP 443
   - UDP 443 (HTTP/3, optional)

   Do **not** open any other port. SSH (22) is already open.

> **Idle reclamation.** Oracle may reclaim an Always Free instance when, over 7 days, 95th-percentile CPU, network **and** memory use are all below 20%. Measured on a test run, this stack uses about **1.4 GB at idle (~12% of 12 GB)**, so a quiet demo site can meet all three conditions. To avoid surprises, either upgrade the account to Pay As You Go (Always Free resources stay free; check Oracle's current terms and set a budget alert), or accept that the instance may need to be recreated. Keep backups off the server either way.

## 2. Point a domain at the server

You need a domain name for HTTPS. If you don't have one, a free subdomain from [DuckDNS](https://www.duckdns.org/) works (`yourname.duckdns.org`).

Create an **A record** pointing to the instance's public IP. Check it before continuing:

```bash
dig +short orderflow.example.com   # must print the server's public IP
```

## 3. Prepare the server

```bash
ssh ubuntu@<public-ip>
git clone https://github.com/mhalkaaf/project-fullstack-app-dotnet.git orderflow
cd orderflow
sudo bash deploy/server-setup.sh
exit                                # log out and back in for the docker group
```

The script installs Docker from Docker's own repository, opens 80/443 in the host firewall (Oracle's Ubuntu images block them with iptables even when the cloud firewall allows them), and enables unattended security updates.

## 4. Configure and start

```bash
ssh ubuntu@<public-ip>
cd orderflow
cp .env.production.example .env.production
chmod 600 .env.production
openssl rand -base64 32 | tr -d '/+=' | cut -c1-32   # run twice: one Postgres, one Grafana password
nano .env.production                                  # set DOMAIN, ACME_EMAIL and both passwords
make prod-up
make prod-status
```

`make prod-up` refuses to start while any `CHANGE-ME` value remains, and Compose refuses to start without the passwords. The first build takes several minutes. Caddy requests the certificate on first start; follow it with `make prod-logs`.

Open `https://<your-domain>` and create an order.

> **Set the passwords before the first start.** PostgreSQL and Grafana store the password when their data volumes are created. Changing `.env.production` later does not change the stored password. If that happens, change it inside PostgreSQL/Grafana, or (fresh install only) `make prod-down` and remove the volumes.

## 5. Reach Grafana and other internal tools

They are not exposed to the internet. Open an SSH tunnel from your laptop:

```bash
ssh -N -L 3009:127.0.0.1:3009 -L 9098:127.0.0.1:9098 -L 8089:127.0.0.1:8089 -L 3010:127.0.0.1:3010 ubuntu@<public-ip>
```

Then browse to <http://localhost:3009> (Grafana), <http://localhost:9098> (Prometheus) and <http://localhost:8089> (Kafka UI) on your laptop. Uptime Kuma also runs in production; add `-L 3010:127.0.0.1:3010` and open <http://localhost:3010>. Create its admin user straight after the first deploy. A monitor on the same server can't tell you when the whole server is down, so pair it with a free external check if you need that.

Portainer is off in production, because Docker socket access is equivalent to root on the server. To use it for a while, start it, tunnel `-L 9448:127.0.0.1:9448`, open <https://localhost:9448> and create the admin user within 5 minutes; stop it again afterwards:

```bash
docker compose -f compose.yaml -f compose.prod.yaml --env-file .env.production --profile portainer up -d portainer
docker compose -f compose.yaml -f compose.prod.yaml --env-file .env.production stop portainer
```

## 6. Backups

```bash
make prod-backup                # writes ~/orderflow-backups/orderflow-<timestamp>.sql.gz
```

Schedule it daily with `crontab -e`:

```cron
30 2 * * * cd $HOME/orderflow && ./deploy/backup-postgres.sh >> $HOME/orderflow-backups/backup.log 2>&1
```

Backups on the same server do not survive losing the server. Copy them elsewhere regularly, for example from your laptop:

```bash
rsync -av ubuntu@<public-ip>:orderflow-backups/ ./orderflow-backups/
```

**Restore** (replaces the current data):

```bash
P="docker compose -f compose.yaml -f compose.prod.yaml --env-file .env.production"
$P stop api worker
gunzip -c ~/orderflow-backups/orderflow-<timestamp>.sql.gz \
  | $P exec -T postgres sh -c 'psql -q -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB"'
$P start api worker
```

## 7. Updating

```bash
cd orderflow
git pull
make prod-up          # rebuilds changed images and recreates changed containers
make prod-status
```

Take a backup first when the change touches the database.

## Troubleshooting

| Symptom | Check |
|---|---|
| Browser cannot connect at all | Cloud firewall (security list) and host firewall: `sudo iptables -L INPUT -n --line-numbers` must show ACCEPT for 80/443 above any REJECT |
| Certificate error / Caddy keeps retrying | DNS must point to this server, and port 80 must be reachable from the internet. `make prod-logs` shows the ACME error |
| A container keeps restarting | `docker compose -f compose.yaml -f compose.prod.yaml --env-file .env.production logs <service>`; `docker stats` to see whether it hits its memory limit |
| App works but no data in Grafana | Run `make prod-status`; check `otel-collector` and `prometheus` are up |

## What this setup does not cover yet

- **No login on the app.** Anyone with the URL can create orders. Fine for a demo; add authentication and rate limiting before real use.
- **Single server.** No redundancy; a server failure means downtime until it is recreated from git and a backup.
- **Builds on the server.** Images are built from source on each `make prod-up`. A later step is to build and push images from CI and deploy them automatically.
