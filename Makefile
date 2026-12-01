# ==============================================================================
# Makefile — Kit de Integração da Infraestrutura (Portal B2B Distribuído)
# Facilitador de comandos para desenvolvimento local de todas as equipes
# ==============================================================================

.PHONY: help env infra-up infra-down up down ps logs clean init-topics \
	aws-app1 aws-app2 aws-msg aws-status aws-ps aws-logs aws-rds-logs \
	aws-sync aws-rds-init aws-rds-migrate aws-rds-reset

help:
	@echo "========================================================================"
	@echo "   KIT DE INTEGRAÇÃO DA INFRAESTRUTURA — COMANDOS RÁPIDOS"
	@echo "========================================================================"
	@echo "  [LOCAL]"
	@echo "  make env           Copia .env.example para .env (primeiro passo)"
	@echo "  make infra-up      Sobe APENAS a infraestrutura base (Postgres, Redpanda, Redis, Gateway e UIs)"
	@echo "  make infra-down    Derruba a infraestrutura base"
	@echo "  make up            Sobe a infraestrutura E todos os 9 microsserviços simulados"
	@echo "  make down          Derruba todos os containers da stack"
	@echo "  make ps            Exibe o status dos containers"
	@echo "  make logs          Exibe os logs em tempo real (Ctrl+C para sair)"
	@echo "  make init-topics   Cria/Verifica os 18 tópicos oficiais no Redpanda"
	@echo ""
	@echo "  [AWS — AMBIENTE DE INTEGRAÇÃO (via scripts/aws-ops.sh)]"
	@echo "  make aws-app1      Conecta via SSM na EC2 app1"
	@echo "  make aws-app2      Conecta via SSM na EC2 app2"
	@echo "  make aws-msg       Conecta via SSM na EC2 de mensageria (rp-2)"
	@echo "  make aws-status    Mostra status das EC2, SSM Agent e Amazon RDS"
	@echo "  make aws-ps        Lista containers rodando em app1, app2 e msg"
	@echo "  make aws-logs      Puxa logs dos containers (ex: make aws-logs NODE=app1 SVC=gateway LINES=100)"
	@echo "  make aws-rds-logs  Mostra logs recentes do PostgreSQL RDS no CloudWatch"
	@echo "  make aws-sync      Faz git pull em app1 e app2"
	@echo "  make aws-rds-migrate  Aplica migrations pendentes do zzMaverick/BDSD no RDS"
	@echo "  make aws-rds-reset    Reseta portal_b2b do zero no RDS e aplica BDSD (pede confirmacao)"
	@echo "========================================================================"

env:
	@if [ ! -f .env ]; then \
		echo "--> Criando arquivo .env a partir de .env.example..."; \
		cp .env.example .env; \
		echo "--> Arquivo .env gerado com sucesso!"; \
	else \
		echo "--> Arquivo .env já existe."; \
	fi

infra-up: env
	@echo "==> Inicializando APENAS infraestrutura base (Postgres, Redpanda, Redis, Gateway, PgAdmin, Kafka UI)..."
	docker compose up -d pg-primary rp-0 rp-1 rp-2 redis gateway pgadmin kafka-ui frontends
	@echo "==> Aguardando estabilização dos serviços (10s)..."
	@sleep 10
	@bash ./scripts/init_topics.sh
	@echo "========================================================================"
	@echo "  INFRAESTRUTURA BASE PRONTA PARA USO!"
	@echo "  - Gateway (Borda):  http://localhost:8080"
	@echo "  - PostgreSQL 16:    localhost:5432 (Banco: portal_b2b)"
	@echo "  - PgAdmin:          http://localhost:5050 (login no .env)"
	@echo "  - Redpanda Kafka:   localhost:19092"
	@echo "  - Kafka UI:         http://localhost:8090"
	@echo "  - Redis (Denylist): localhost:6379"
	@echo "========================================================================"

infra-down:
	@echo "==> Encerrando serviços de infraestrutura..."
	docker compose stop pg-primary rp-0 rp-1 rp-2 redis gateway pgadmin kafka-ui frontends

up: env
	@echo "==> Inicializando toda a stack completa (Infraestrutura + 9 Microsserviços)..."
	docker compose up -d
	@echo "==> Aguardando estabilização dos serviços (15s)..."
	@sleep 15
	@bash ./scripts/init_topics.sh
	@echo "==> Stack completa no ar!"

down:
	@echo "==> Encerrando e removendo todos os containers..."
	docker compose down -v
	@echo "==> Stack finalizada."

ps:
	docker compose ps

logs:
	docker compose logs -f

init-topics:
	@bash ./scripts/init_topics.sh

# ==============================================================================
# Atalhos AWS (requer aws-cli configurado; `ssh` requer session-manager-plugin)
# ==============================================================================
NODE  ?= all
SVC   ?=
LINES ?= 80
REF   ?= main

aws-app1:
	@./scripts/aws-ops.sh ssh app1

aws-app2:
	@./scripts/aws-ops.sh ssh app2

aws-msg:
	@./scripts/aws-ops.sh ssh msg

aws-status:
	@./scripts/aws-ops.sh status

aws-ps:
	@./scripts/aws-ops.sh ps $(NODE)

aws-logs:
	@./scripts/aws-ops.sh logs $(NODE) $(SVC) $(LINES)

aws-rds-logs:
	@./scripts/aws-ops.sh cw-logs rds 30

aws-sync:
	@./scripts/aws-ops.sh sync

aws-rds-init:
	@./scripts/aws-ops.sh rds-init

aws-rds-migrate:
	@./scripts/aws-ops.sh rds-migrate $(REF)

aws-rds-reset:
	@./scripts/aws-ops.sh rds-reset
