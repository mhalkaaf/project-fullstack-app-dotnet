.DEFAULT_GOAL := help

.PHONY: help restore build up down restart status logs config smoke pgbouncer pgbouncer-stats clean prod-check prod-config prod-up prod-down prod-status prod-logs prod-backup

help: ## Show available commands
	@awk 'BEGIN {FS = ":.*## "; printf "OrderFlow commands:\n"} /^[a-zA-Z_-]+:.*## / {printf "  %-12s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

restore: ## Restore pinned .NET dependencies
	dotnet restore OrderFlow.sln

build: ## Compile the .NET 10 backend
	dotnet build OrderFlow.sln -c Release --no-restore

up: ## Build and start the complete stack
	docker compose up --build -d

down: ## Stop the stack and retain its data
	docker compose down

restart: ## Restart application containers
	docker compose restart frontend api worker

status: ## Show container and health status
	docker compose ps

logs: ## Follow application logs
	docker compose logs --follow frontend api worker

config: ## Validate and render the Compose configuration
	docker compose config --quiet

smoke: ## Run the local smoke test
	node ./scripts/smoke-test.mjs

pgbouncer: ## Open the PgBouncer admin console (SHOW POOLS; SHOW STATS; ...)
	docker compose exec pgbouncer sh -c 'PGPASSWORD="$$DB_PASSWORD" psql -h 127.0.0.1 -U "$$DB_USER" pgbouncer'

pgbouncer-stats: ## Print PgBouncer pools, stats and real PostgreSQL connections
	@docker compose exec -T pgbouncer sh -c 'PGPASSWORD="$$DB_PASSWORD" psql -h 127.0.0.1 -U "$$DB_USER" pgbouncer -c "SHOW POOLS;" -c "SHOW STATS;"'
	@printf 'PostgreSQL client backends: '
	@docker compose exec -T postgres sh -c 'psql -U "$$POSTGRES_USER" -d "$$POSTGRES_DB" -tAc "SELECT count(*) FROM pg_stat_activity WHERE backend_type = '"'"'client backend'"'"' AND pid <> pg_backend_pid()"'

clean: ## Remove containers and project volumes
	docker compose down --volumes --remove-orphans

# --- Production (single VPS). See docs/deployment.md --------------------------
PROD_COMPOSE := docker compose -f compose.yaml -f compose.prod.yaml --env-file .env.production

prod-check: ## Check .env.production exists and has no CHANGE-ME values
	@test -f .env.production || { echo "Missing .env.production (copy .env.production.example)"; exit 1; }
	@! grep -n 'CHANGE-ME' .env.production || { echo "Replace the CHANGE-ME values above in .env.production"; exit 1; }
	@echo ".env.production looks complete"

prod-config: prod-check ## Validate the production Compose configuration
	$(PROD_COMPOSE) config --quiet

prod-up: prod-check ## Build and start the production stack
	$(PROD_COMPOSE) up --build -d

prod-down: ## Stop the production stack (data is kept)
	$(PROD_COMPOSE) down

prod-status: ## Show production container status
	$(PROD_COMPOSE) ps

prod-logs: ## Follow production logs for Caddy and the application
	$(PROD_COMPOSE) logs --follow caddy frontend api worker

prod-backup: ## Dump PostgreSQL to ~/orderflow-backups (keeps 7 days)
	./deploy/backup-postgres.sh
