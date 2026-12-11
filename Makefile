# ==============================================================================
# Makefile — Kit de Integração da Infraestrutura (Portal B2B Distribuído)
# Facilitador de comandos para desenvolvimento local e operação AWS
# ==============================================================================

.PHONY: help env certs infra-up infra-down up down ps logs clean init-topics \
	deploy rolling-update infra-check scan \
	aws-app1 aws-app2 aws-msg aws-status aws-ps aws-check \
	aws-pgadmin aws-kafka-ui aws-uptime-kuma aws-rds-tunnel \
	aws-test-all aws-test-borda aws-test-ratelimit aws-test-redpanda aws-test-seguranca aws-test-failover \
	aws-secrets aws-deploy-all aws-workflows \
	aws-logs aws-rds-logs aws-sync aws-rds-init aws-rds-migrate aws-rds-reset

VERSION ?= 1.0.0

help:
	@echo "========================================================================"
	@echo "   KIT DE INTEGRAÇÃO DA INFRAESTRUTURA — COMANDOS RÁPIDOS"
	@echo "========================================================================"
	@echo "  [LOCAL]"
	@echo "  make env            Copia .env.example para .env (primeiro passo)"
	@echo "  make certs          Gera certificados TLS locais do Redpanda (RNF-20)"
	@echo "  make infra-up       Sobe APENAS a infraestrutura base (Postgres, Redpanda, Redis, Gateway e UIs)"
	@echo "  make infra-down     Derruba a infraestrutura base"
	@echo "  make up             Sobe a infraestrutura E todos os 9 microsserviços simulados"
	@echo "  make deploy         Deploy automatizado completo com espera de /health/ready (RFI-11)"
	@echo "  make rolling-update Rolling update zero-downtime app1->app2 (ex: make rolling-update VERSION=1.1.0)"
	@echo "  make infra-check    Executa verificação automatizada da jurisdição da Infra (RFI-12)"
	@echo "  make scan           Executa varredura Trivy (0 CRITICAL) no Gateway e Health-Aggregator (RNF-26)"
	@echo "  make down           Derruba todos os containers da stack"
	@echo "  make ps             Exibe o status dos containers locais em formato compacto"
	@echo "  make logs           Exibe os logs em tempo real (Ctrl+C para sair)"
	@echo "  make init-topics    Cria/Verifica os 30 tópicos, 9 DLTs e Schema Registry BACKWARD"
	@echo ""
	@echo "  [AWS — AMBIENTE DE INTEGRAÇÃO (via scripts/aws-ops.sh)]"
	@echo "  make aws-app1         Conecta via SSM na EC2 app1"
	@echo "  make aws-app2         Conecta via SSM na EC2 app2"
	@echo "  make aws-msg          Conecta via SSM na EC2 de mensageria (rp-2)"
	@echo "  make aws-pgadmin      Abre túnel SSM para o PgAdmin web (http://127.0.0.1:5050; opcional PORT=5050)"
	@echo "  make aws-kafka-ui     Abre túnel SSM para o Kafka UI (http://127.0.0.1:8090; opcional PORT=8090)"
	@echo "  make aws-uptime-kuma  Abre túnel SSM para o Uptime Kuma (http://127.0.0.1:3001; opcional PORT=3001)"
	@echo "  make aws-rds-tunnel   Abre túnel SSM direto para o RDS:5432 (opcional PORT=5432)"
	@echo "  make aws-status       Mostra status das EC2, SSM Agent e Amazon RDS"
	@echo "  make aws-ps           Lista containers em tabela compacta (1 linha/container; NODE=app1|app2|msg|all)"
	@echo "  make aws-check        Valida toda a infra na AWS (EC2, SSM, RDS, ALB, 301, /health/ready, containers)"
	@echo "  make aws-secrets      Atualiza AWS_ACCESS_KEY_ID/SECRET nos 8 repos GitHub via Terraform outputs"
	@echo "  make aws-deploy-all   Dispara workflows de deploy AWS (ex: make aws-deploy-all DELAY=12 FILTER=produtos)"
	@echo "  make aws-workflows    Mostra status compacto das últimas execuções de deploy no GitHub Actions"
	@echo "  make aws-logs         Puxa logs dos containers (ex: make aws-logs NODE=app1 SVC=gateway LINES=100)"
	@echo "  make aws-rds-logs     Mostra logs recentes do PostgreSQL RDS no CloudWatch"
	@echo "  make aws-sync         Faz git pull em app1 e app2"
	@echo "  make aws-rds-migrate  Aplica migrations pendentes do zzMaverick/BDSD no RDS"
	@echo "  make aws-rds-reset    Reseta portal_b2b do zero no RDS e aplica BDSD (pede confirmacao)"
	@echo ""
	@echo "  [TESTES & PROVAS DE BANCA — AWS (via scripts/aws-demo-tests.sh)]"
	@echo "  make aws-test-all        Roda todos os testes nao-destrutivos (borda + redpanda + seguranca + ratelimit)"
	@echo "  make aws-test-borda      Valida Redirect 301, HTTPS, balanceamento app1/app2, 9 APIs, 7 Fronts e JWKS"
	@echo "  make aws-test-redpanda   Valida 3 brokers (2+1), bloqueio sem TLS, 30 topicos+9 DLTs RF=3 e BACKWARD"
	@echo "  make aws-test-seguranca  Valida SGs sem SSH/0.0.0.0, RDS Multi-AZ, rotacao 90d, .env segregado e ECR"
	@echo "  make aws-test-ratelimit  Valida Rate Limiting (HTTP 429) e limite de payload > 1MB (HTTP 413)"
	@echo "  make aws-test-failover   Demo ao vivo: para gateway na app1, prova continuidade via app2 e religa"
	@echo "========================================================================"

env:
	@if [ ! -f .env ]; then \
		echo "--> Criando arquivo .env a partir de .env.example..."; \
		cp .env.example .env; \
		echo "--> Arquivo .env gerado com sucesso!"; \
	else \
		echo "--> Arquivo .env já existe."; \
	fi

certs:
	@bash ./scripts/gen_certs.sh

infra-up: env certs
	@echo "==> Inicializando APENAS infraestrutura base (Postgres, Redpanda TLS/SASL, Redis, Gateway, Health-Aggregator e UIs)..."
	docker compose up -d pg-primary pg-replica rp-0 rp-1 rp-2 redis health-aggregator gateway pgadmin kafka-ui uptime-kuma frontends
	@echo "==> Aguardando estabilização dos serviços (12s)..."
	@sleep 12
	@bash ./scripts/init_topics.sh
	@echo "========================================================================"
	@echo "  INFRAESTRUTURA BASE PRONTA PARA USO!"
	@echo "  - Gateway (Borda):  https://localhost:8443 (HTTP 8080 -> 301 HTTPS)"
	@echo "  - PostgreSQL 17:    127.0.0.1:5432 (Primário) / 5433 (Réplica)"
	@echo "  - PgAdmin:          http://127.0.0.1:5050 (login no .env; servidores pré-carregados)"
	@echo "  - Redpanda Kafka:   127.0.0.1:19092 (TLS + SASL/SCRAM-SHA-256)"
	@echo "  - Kafka UI:         http://127.0.0.1:8090 (login no .env)"
	@echo "  - Uptime Kuma:      http://127.0.0.1:3001"
	@echo "  - Redis (Denylist): 127.0.0.1:6379"
	@echo "========================================================================"

infra-down:
	@echo "==> Encerrando serviços de infraestrutura..."
	docker compose stop pg-primary pg-replica rp-0 rp-1 rp-2 redis health-aggregator gateway pgadmin kafka-ui uptime-kuma frontends

up: env certs
	@echo "==> Inicializando toda a stack completa (Infraestrutura + Observabilidade + 9 Microsserviços app1/app2)..."
	docker compose up -d --build
	@echo "==> Aguardando estabilização dos serviços (15s)..."
	@sleep 15
	@bash ./scripts/init_topics.sh
	@echo "==> Stack completa no ar!"

deploy:
	@bash ./scripts/deploy.sh

rolling-update:
	@bash ./scripts/rolling_update.sh "$(VERSION)"

infra-check:
	@bash ./scripts/infra-check.sh

scan:
	@echo "==> Executando varredura Trivy (0 CRITICAL) nas imagens da Infraestrutura (RNF-26)..."
	@if command -v trivy >/dev/null 2>&1; then \
		docker build -t portal-b2b/gateway:scan ./gateway && \
		docker build -t portal-b2b/health-aggregator:scan ./gateway/healthcheck && \
		trivy image --severity CRITICAL --exit-code 1 --ignore-unfixed portal-b2b/gateway:scan && \
		trivy image --severity CRITICAL --exit-code 1 --ignore-unfixed portal-b2b/health-aggregator:scan; \
	else \
		echo "AVISO: trivy não encontrado localmente. Instale em https://trivy.dev ou rode via CI (GitHub Actions)."; \
		exit 1; \
	fi

down:
	@echo "==> Encerrando e removendo todos os containers..."
	docker compose down -v
	@echo "==> Stack finalizada."

ps:
	@docker compose ps -a --format "table {{.Name}}\t{{.Service}}\t{{.Status}}"

logs:
	docker compose logs -f

init-topics:
	@bash ./scripts/init_topics.sh

# ==============================================================================
# Atalhos AWS (requer aws-cli configurado; `ssh` requer session-manager-plugin)
# ==============================================================================
NODE   ?= all
SVC    ?=
LINES  ?= 80
REF    ?= main
DELAY  ?= 12
FILTER ?=

aws-app1:
	@./scripts/aws-ops.sh ssh app1

aws-app2:
	@./scripts/aws-ops.sh ssh app2

aws-msg:
	@./scripts/aws-ops.sh ssh msg

aws-pgadmin:
	@./scripts/aws-ops.sh pgadmin $(if $(PORT),$(PORT),5050)

aws-kafka-ui:
	@./scripts/aws-ops.sh kafka-ui $(if $(PORT),$(PORT),8090)

aws-uptime-kuma:
	@./scripts/aws-ops.sh uptime-kuma $(if $(PORT),$(PORT),3001)

aws-rds-tunnel:
	@./scripts/aws-ops.sh rds-tunnel $(if $(PORT),$(PORT),5432)

aws-status:
	@./scripts/aws-ops.sh status

aws-ps:
	@./scripts/aws-ops.sh ps $(NODE)

aws-check:
	@./scripts/aws-ops.sh check

aws-secrets:
	@./scripts/aws-ops.sh gh-secrets

aws-deploy-all:
	@./scripts/aws-ops.sh gh-deploy "$(REF)" "$(DELAY)" "$(FILTER)"

aws-workflows:
	@./scripts/aws-ops.sh gh-runs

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

# ==============================================================================
# Testes e Provas de Banca AWS (scripts/aws-demo-tests.sh)
# ==============================================================================
aws-test-all:
	@./scripts/aws-demo-tests.sh all

aws-test-borda:
	@./scripts/aws-demo-tests.sh borda

aws-test-redpanda:
	@./scripts/aws-demo-tests.sh redpanda

aws-test-seguranca:
	@./scripts/aws-demo-tests.sh seguranca

aws-test-ratelimit:
	@./scripts/aws-demo-tests.sh ratelimit

aws-test-failover:
	@./scripts/aws-demo-tests.sh failover
