# KIT DE INTEGRAÇÃO DA INFRAESTRUTURA — PORTAL B2B DISTRIBUÍDO
**Ambiente Local, Boilerplates de Microsserviços, Infraestrutura AWS e Contratos de Integração**  
**Emissor:** Equipe de Infraestrutura e DevOps (Pedro Cardoso, Antoniel Brito, Flaelisnanda Dacio)  
**Repositório Oficial:** [`Printf-PedroCardoso/portal-b2b-kit-infra`](https://github.com/Printf-PedroCardoso/portal-b2b-kit-infra)  
**Disciplina:** Sistemas Distribuídos — 2026

---

## 1. O que é este Kit?

Este repositório contém toda a **fundação compartilhada de infraestrutura local (Docker Compose) e em nuvem (Terraform AWS)** preparada pela Equipe de Infraestrutura para os 9 grupos de trabalho do projeto integrado do **Portal B2B Distribuído**.

### O que já está pronto para uso:
- **Banco de Dados Relacional:** **PostgreSQL 17.6** (`postgres:17.6-alpine` local com `pg-primary` + `pg-replica` em streaming replication; **Amazon RDS PostgreSQL 17** na AWS) com o banco `portal_b2b` inicializado a partir do modelo oficial da Equipe de Banco de Dados ([`zzMaverick/BDSD`](https://github.com/zzMaverick/BDSD)) — **13 tabelas no schema `public`**, carga inicial de perfis e as 9 roles `svc_*` com permissões DML (incluindo `ALTER DEFAULT PRIVILEGES`). *(O script legado de 9 schemas isolados é mantido apenas como referência histórica em `database/01-init.legacy.sql`.)*
- **Barramento de Mensageria:** Cluster **Redpanda v24.1.8 de 3 brokers** (`rp-0`, `rp-1`, `rp-2`, compatível 100% com a API Apache Kafka) na porta `19092`, com **TLS + SASL/SCRAM-SHA-256** no ambiente local e os **31 tópicos oficiais + 9 DLTs (40 tópicos)** pré-configurados (15 de negócio + 6 de governança/estado do Identity-Service, incluindo `empresa_atualizada` e `usuario_atualizado` compactados + 4 de Logística e Transporte + 4 de Fornecimento e Produtos + 1 de Compra/Demanda/Mercado + 1 de Negociação e Pedidos) e Schema Registry em modo `BACKWARD` na porta `18081`.
- **Redis (Denylist de Tokens):** Instância `redis:7.4.6-alpine` na porta `6379` (AOF, `maxmemory 256mb`, política `volatile-lru`) para revogação imediata de tokens no logout do Identity-Service.
- **Ponto Único de Borda e Health Check Profundo:** **Gateway Nginx** (`nginx:1.30-alpine`, non-root) nas portas `8080` (HTTP → `301` para HTTPS) e `8443` (HTTPS TLS 1.2/1.3) + **`health-aggregator`** (`/health/ready`, `/health/live`, `/version`), roteando `/api/v1/*` (incluindo `/api/v1/auth/`, `/api/v1/tenants`, `/api/v1/users/`, `/api/v1/economic-groups`, `/api/v1/platform/` e `/.well-known/jwks.json`) e os 7 subcaminhos de front-ends (`/usuarios/`, `/produtos/`, `/fornecimentos/`, `/demanda/`, `/negociacao/`, `/pedidos/`, `/logistica/`), com rate limiting (`100 req/s`, `burst=50` → `429`), limite de payload (`1 MB` → `413`) e injeção de `X-Correlation-Id`.
- **Painéis Administrativos e Observabilidade Local (escuta restrita a `127.0.0.1`):**
  - **PgAdmin 4** (`5050`), **Kafka UI** (`8090`, com login + TLS/SASL) e **Uptime Kuma** (`3001`);
  - **Prometheus** (`9090`), **Alertmanager** (`9093`), **Grafana** (`3000`, com dashboard pronto), **Loki + Promtail** (`3100`), **Jaeger** (`16686`) e exporters (`cadvisor`, `node-exporter`, `postgres-exporter`, `kafka-exporter`).
- **Esqueletos dos Microsserviços (Boilerplates):** 9 projetos base em FastAPI (`services/*-service`) usados como **aceleradores locais em memória** (já com `/health`, `/health/live`, `/health/ready`, `/version`, `/metrics` Prometheus, OpenTelemetry, `/docs` e RFC 7807). As implementações definitivas de cada domínio ficam nos repositórios oficiais listados na Seção 5.

---

## 2. Estrutura do Repositório

```text
kit-integracao-infraestrutura/
├── .github/workflows/                      # Pipelines CI/CD da Infra (deploy-infra.yml, schedule-stop-start.yml)
├── terraform/                              # Infraestrutura AWS como Código (IaC — 11 módulos)
│   ├── envs/                               # Ambientes AWS: integracao, hml e prod
│   ├── modules/                            # network, security, compute_app, compute_msg, rds, alb, ecr, secrets, observability, budgets, scheduler
│   ├── scripts/                            # Bootstrap EC2 (user_data_app.sh, user_data_msg.sh)
│   └── README.md                           # Guia de provisionamento Terraform na AWS
├── docs/                                   # Documentação técnica, guias de deploy e templates CI/CD
│   ├── arquitetura-aws.md                  # Arquitetura de referência na AWS, ADRs, custos e runbook DR
│   ├── guia-iniciante-aws.md               # Guia passo a passo para operar o ambiente AWS
│   ├── 03-REQUISITOS-PORTAL-B2B-v1.0.md    # Especificação oficial de requisitos (v1.1)
│   ├── JURISDICAO-INFRA-E-DEMARCACAO-REQUISITOS.md # Demarcação formal entre Infraestrutura e demais grupos
│   ├── GUIA-DEPLOY-GRUPOS.md               # Deploy automático de microsserviços na AWS via GitHub Actions
│   ├── GUIA-DEPLOY-FRONTEND.md             # Deploy automático do front-end unificado na AWS
│   ├── GUIA-DEPLOY-BANCO.md                # Deploy automático de migrations PostgreSQL 17 (BDSD) no RDS
│   ├── GUIA-ACESSO-RDS-DBA.md              # Acesso direto ao Amazon RDS via túnel SSM para a Equipe de BD
│   ├── GUIA-OBSERVABILIDADE-GRUPOS.md      # Logs JSON, Prometheus /metrics e OpenTelemetry/X-Ray
│   ├── EVIDENCIA-EXERCICIO-RTO-hml.md      # Evidência real do exercício DR/RTO em hml (51,60 min <= 60 min)
│   ├── PLANO-INTEGRACAO-RDS-BDSD.md        # Registro histórico da migração PG 17 + integração BDSD
│   ├── grupos_trabalho.md                  # Lista oficial dos 9 grupos, integrantes e repositórios
│   └── templates/                          # Templates GitHub Actions (deploy-microservico.yml, deploy-banco-bdsd.yml)
├── database/
│   ├── init/                               # Bootstrap PostgreSQL 17.6 (00_criar_banco, 01_estrutura, 02_carga_perfis, 99_bootstrap)
│   ├── permissions/                        # Roles svc_* + replicator e GRANTs no schema public
│   ├── config/                             # pg_hba.conf e pgadmin_servers.json (pg-primary e pg-replica)
│   └── 01-init.legacy.sql                  # Script legado de 9 schemas (apenas referência histórica, não montado)
├── gateway/
│   ├── Dockerfile                          # Imagem multi-stage não-root (nginx:1.30-alpine) com cert autoassinado
│   ├── nginx.conf                          # Gateway local (HTTP 8080 -> 301 HTTPS 8443, rate limit, TLS)
│   ├── nginx.aws.conf                      # Gateway nas EC2 AWS (HTTP 8080 atrás do ALB, X-Forwarded-For seguro)
│   ├── common_routes.conf                  # Regras de roteamento local para APIs (8101–8109) e 7 front-ends
│   ├── security_headers.conf               # Cabeçalhos básicos de segurança HTTP (nosniff, SAMEORIGIN, Referrer-Policy)
│   ├── cors_identity_*.conf                # Preflight 204 e cabeçalhos CORS restritos às rotas do Identity-Service
│   ├── upstreams/                          # default.conf (app1+app2) e app3.conf.example (escala horizontal)
│   └── healthcheck/                        # Serviço health-aggregator (:8089) para /health/ready profundo
├── frontends/                              # Nginx + apps dos 7 domínios (logistica completo + 6 páginas base)
├── observabilidade/                        # Prometheus, alerts, Alertmanager, Promtail, Grafana, ADOT e CloudWatch Agent
├── scripts/
│   ├── README.md                           # Catálogo completo dos 17 scripts locais e AWS
│   ├── gen_certs.sh                        # Gera CA e certificados TLS locais do Redpanda (./certs/redpanda)
│   ├── init_topics.sh                      # Cria/valida os 31 tópicos oficiais + 9 DLTs + Schema Registry BACKWARD
│   ├── deploy.sh / rolling_update.sh       # Deploy local ativo-ativo e rolling update zero-downtime
│   ├── infra-check.sh                      # Validação estática e dinâmica da infraestrutura
│   └── aws-*.sh                            # Operação AWS (ops, demo-tests, sync-env, deploy-service, init/migrate-rds, redpanda-cluster, observability, rto-exercise, bootstrap-tfstate)
├── services/
│   ├── common/                             # Módulos Python compartilhados (logger, errors, auth, health, telemetry, events, etc.)
│   │   └── CONTRACTS.md                    # Apontamento único para o CONTRACTS.md da raiz
│   └── *-service/                          # 9 boilerplates FastAPI locais (:8101 a :8109, armazenamento em memória)
├── .env.example                            # Modelo de variáveis de ambiente (sem segredos reais)
├── docker-compose.yml                      # Stack local completa (40 containers: app1+app2, PG 17, Redpanda 3x, Redis, Observabilidade)
├── docker-compose.app3.yml                 # Override local para escalar a 3ª instância (app3)
├── docker-compose.aws.yml                  # Stack de produção/integração executada nas EC2 app1 e app2
├── docker-compose.admin.aws.yml            # PgAdmin, Kafka UI e Uptime Kuma na EC2 app1 via SSM (127.0.0.1)
├── checklist_producao.txt                  # Roteiro de virada para HA/produção e checklist final da Infra
├── Makefile                                # Atalhos locais e AWS (`make help`)
├── CONTRACTS.md                            # Fonte única da verdade: catálogo dos 31 eventos + 9 DLTs
├── ORIENTACOES-ARQUITETURA-GRUPOS.md       # Guia unificado de diretrizes arquiteturais para os 9 grupos
└── README.md                               # Este manual de início rápido
```

---

## 3. Guia Rápido: Como Subir a Infraestrutura em 3 Passos

### Pré-requisitos:
- **Docker** e **Docker Compose v2** instalados na máquina (recomendado: 16 GB RAM, 4 vCPU para stack completa).

### Passo 1: Clonar o Repositório e Configurar o `.env`
```bash
# Copia as variáveis padrão para o arquivo .env (ajuste as senhas locais conforme desejado)
make env
# (Ou: cp .env.example .env)
```

### Passo 2: Inicializar a Infraestrutura Base Compartilhada
Recomendamos usar o `Makefile`, que gera automaticamente os certificados TLS do Redpanda (`scripts/gen_certs.sh`), sobe todos os componentes de base e cria os **31 tópicos + 9 DLTs**:
```bash
make infra-up
```
*Se preferir executar os comandos diretamente sem `make`:*
```bash
# 1. Gera os certificados TLS locais do cluster Redpanda (obrigatório para rp-0/1/2)
bash ./scripts/gen_certs.sh
# 2. Sobe a infraestrutura base (PG 17 primário+réplica, Redpanda 3x, Redis, Gateway, Health Aggregator, UIs e Front-ends)
docker compose up -d pg-primary pg-replica rp-0 rp-1 rp-2 redis health-aggregator gateway pgadmin kafka-ui uptime-kuma frontends
# 3. Cria os 31 tópicos oficiais, 9 DLTs e configura o Schema Registry em BACKWARD
bash ./scripts/init_topics.sh
```

### Passo 3: Acessar os Painéis no seu Navegador

| Serviço | URL de Acesso Local | Credenciais Padrão (`.env`) |
|---|---|---|
| **Gateway Oficial (Borda)** | `https://localhost:8443` (`http://localhost:8080` redireciona `301 → HTTPS`) | — (Use `curl -k` em testes locais com cert autoassinado) |
| **Kafka UI (Mensageria Redpanda)** | `http://127.0.0.1:8090` | **Login:** `${KAFKA_UI_USER}` / `${KAFKA_UI_PASSWORD}` (`RNF-21`) |
| **PgAdmin 4 (Web UI do PostgreSQL)** | `http://127.0.0.1:5050` | **Login:** `${PGADMIN_DEFAULT_EMAIL}` / `${PGADMIN_DEFAULT_PASSWORD}` (lista `pg-primary` e `pg-replica`) |
| **Uptime Kuma (Disponibilidade)** | `http://127.0.0.1:3001` | Configurado no primeiro acesso (escuta restrita a `127.0.0.1`) |
| **PostgreSQL 17.6 Direto (DBeaver / DataGrip)** | `127.0.0.1:5432` (primário) / `127.0.0.1:5433` (réplica) | **Banco:** `portal_b2b` / **User:** `${POSTGRES_MASTER_USER}` / **Senha:** `${POSTGRES_MASTER_PASSWORD}` |
| **Redis (Denylist Identity)** | `127.0.0.1:6379` | Acesso local na rede `portal-net` (AOF, 256 MB) |
| **Observabilidade (quando via `make up`)** | Grafana `127.0.0.1:3000`, Prometheus `9090`, Alertmanager `9093`, Loki `3100`, Jaeger `16686` | Grafana: `${GRAFANA_ADMIN_USER}` / `${GRAFANA_ADMIN_PASSWORD}` |

> [!TIP]
> **Servidores PostgreSQL pré-configurados no PgAdmin (`RFI-13.1`):**  
> Ao fazer login no PgAdmin (`http://127.0.0.1:5050`), os servidores `pg-primary` e `pg-replica` já aparecem pré-cadastrados via `database/config/pgadmin_servers.json`. Utilize as senhas definidas no seu `.env` local (nunca versione senhas reais no Git — `RFI-14`, `CA-07`).

---

## 4. Como Desenvolver o Microsserviço do seu Grupo

> [!NOTE]
> Os projetos dentro de `services/*-service/` neste repositório são **boilerplates aceleradores em memória** (para smoke tests e validação da borda/gateway sem depender dos repositórios externos). O desenvolvimento oficial de cada serviço ocorre no **repositório próprio do seu grupo** (tabela na Seção 5).

### Modo A — Desenvolvimento Local Ágil (Recomendado)
Suba a infraestrutura compartilhada no Docker (`make infra-up`) e rode o repositório real do seu microsserviço na sua máquina apontando para:
- **PostgreSQL 17.6:** `127.0.0.1:5432` (banco `portal_b2b`, schema `public`, usuário `svc_<dominio>`).
- **Redpanda (Kafka):** `127.0.0.1:19092` (com `SASL_SSL` / `SCRAM-SHA-256` e CA em `./certs/redpanda/ca.crt`).
- **Schema Registry:** `http://127.0.0.1:18081`.
- **Redis:** `127.0.0.1:6379`.

Caso queira testar rapidamente um boilerplate do kit:
```bash
cd services/demanda-service
python -m venv venv
source venv/bin/activate  # No Windows: .\venv\Scripts\activate
pip install -r requirements.txt
PYTHONPATH=.. uvicorn main:app --reload --port 8104
```
Acesse a documentação Swagger em `http://localhost:8104/docs` ou via Gateway em `https://localhost:8443/api/v1/demandas` (usando `curl -k` em testes locais).

### Modo B — Execução da Stack Completa em Contêineres (Ativo-Ativo + Observabilidade)
Para subir todos os 40 containers (`app1` + `app2`, PostgreSQL 17, Redpanda 3x, Redis, Gateway, Front-ends e stack completa de observabilidade):
```bash
make up
# Validação automatizada da infraestrutura:
make infra-check
# Para parar e limpar volumes:
make down
```
Para testar o deploy completo (`scripts/deploy.sh`) ou rolling update local (`scripts/rolling_update.sh`):
```bash
make deploy
make rolling-update VERSION=1.0.1
```

---

## 5. Repositórios Oficiais, Portas e Credenciais por Grupo

> [!IMPORTANT]
> **Modelo de Banco Adotado (PostgreSQL 17 — `zzMaverick/BDSD`):**  
> Em comum acordo com o Grupo de Banco de Dados, o banco `portal_b2b` (local e AWS RDS) foi atualizado para **PostgreSQL 17** usando o modelo unificado do repositório [`zzMaverick/BDSD`](https://github.com/zzMaverick/BDSD) no schema **`public`** (com evoluções versionadas em `migrations/`). Cada microsserviço autentica com sua credencial DML dedicada (`svc_*`), mantendo o **isolamento lógico por domínio** (sem queries/joins em tabelas de outros domínios). O modelo anterior de 9 schemas isolados é preservado apenas para histórico em `database/01-init.legacy.sql`.

| Grupo de Trabalho | Serviços / Componentes | Porta | Usuário DML (PG 17) | Variável de Senha (`.env` local) | Repositório Oficial (GitHub) |
|---|---|:---:|:---:|:---:|---|
| **1. Autenticação (Equipe A)** | `usuarios-service` (Identity-Service) | `8101` | `svc_usuarios` | `SVC_USUARIOS_PASSWORD` | [`Matheus-Allvz/Identity-Service`](https://github.com/Matheus-Allvz/Identity-Service) |
| **2. Fornecimento e Produtos** | `produtos-service`<br>`fornecimentos-service` | `8102`<br>`8103` | `svc_produtos`<br>`svc_fornecimentos` | `SVC_PRODUTOS_PASSWORD`<br>`SVC_FORNECIMENTOS_PASSWORD` | [`davicalvarenga/Sistema-MicServ-SD`](https://github.com/davicalvarenga/Sistema-MicServ-SD) |
| **3. Compra e Demanda** | `demanda-service` | `8104` | `svc_demanda` | `SVC_DEMANDA_PASSWORD` | [`LuccaStuart/portal-b2b-compra-demanda`](https://github.com/LuccaStuart/portal-b2b-compra-demanda) |
| **4. Mercado, Negociação e Pedidos** | `mercado-service`<br>`negociacao-service`<br>`pedidos-service` | `8105`<br>`8106`<br>`8107` | `svc_mercado`<br>`svc_negociacao`<br>`svc_pedidos` | `SVC_MERCADO_PASSWORD`<br>`SVC_NEGOCIACAO_PASSWORD`<br>`SVC_PEDIDOS_PASSWORD` | [`brunnoalexcson/portal-b2b-mercado-negociacao-pedidos`](https://github.com/brunnoalexcson/portal-b2b-mercado-negociacao-pedidos) |
| **5. Logística e Transporte** | `logistica-service`<br>`transportadoras-service` | `8108`<br>`8109` | `svc_logistica`<br>`svc_transportadoras` | `SVC_LOGISTICA_PASSWORD`<br>`SVC_TRANSPORTADORAS_PASSWORD` | [`ArrozbR/portal-b2b-logistica-transporte`](https://github.com/ArrozbR/portal-b2b-logistica-transporte) |
| **6. Banco de Dados** | DDL, `migrations/` e carga `portal_b2b` | `5432` | `portal_ddl` (AWS)<br>`portal_admin` (admin) | Secrets Manager / `.env` | [`zzMaverick/BDSD`](https://github.com/zzMaverick/BDSD) |
| **7. UX / UI** | Front-end unificado / 7 subcaminhos | `80` (container) / `8443` (GW) | — | — | [`HugoParzival007/portal-b2b-UI-UX`](https://github.com/HugoParzival007/portal-b2b-UI-UX) |
| **8. Teste e Qualidade (QA)** | Suíte independente, auditoria e carga | — | — | — | [`AmandaBfa/AED---Processo-e-Artefato-SD-`](https://github.com/AmandaBfa/AED---Processo-e-Artefato-SD-) |
| **9. Infraestrutura e DevOps** | Kit local, Terraform AWS, Gateway, Redpanda, CI/CD, Observabilidade | `8080/8443` (GW)<br>`19092` (Kafka)<br>`6379` (Redis) | Gestão da plataforma | Secrets Manager / `.env` | [`Printf-PedroCardoso/portal-b2b-kit-infra`](https://github.com/Printf-PedroCardoso/portal-b2b-kit-infra) |

*(Na AWS, o script `scripts/aws-sync-env.sh` injeta automaticamente `DB_HOST`, `DB_USER`, `DB_PASSWORD`, `DATABASE_URL` com `sslmode=require` usando os nomes `DB_PASS_SVC_*` vindos do AWS Secrets Manager.)*

---

## 6. As 5 Regras Inegociáveis de Integração

1. **Prefixo de Rota:** Todas as rotas de negócio devem começar com `/api/v1/<servico>`.
2. **Endpoints Obrigatórios:** Toda API deve implementar `GET /health`, `GET /health/live`, `GET /health/ready`, `GET /metrics` (Prometheus real) e `GET /docs`.
3. **Erros Padronizados (RFC 7807):** Respostas de erro devem usar `application/problem+json` com `type`, `title`, `status`, `detail`, `instance` e `correlationId`.
4. **Isolamento de Domínio no Banco:** Mesmo com as tabelas consolidadas sob gestão do `zzMaverick/BDSD` (`public` + migrations), nenhum microsserviço deve fazer `SELECT`/`JOIN`/escrita em tabelas de outros domínios — toda integração entre domínios ocorre via eventos no Redpanda (ou API pública quando necessário).
5. **Pool de Conexões:** Configure seu pool de banco para no **máximo 5 conexões ativas** por instância (`DB_POOL_MAX=5`).

---

## 7. Índice Completo da Documentação

### Diretrizes Gerais e Contratos
- [**`ORIENTACOES-ARQUITETURA-GRUPOS.md`**](ORIENTACOES-ARQUITETURA-GRUPOS.md) — manual unificado de arquitetura, banco, eventos, RBAC, LGPD e SLAs.
- [**`CONTRACTS.md`**](CONTRACTS.md) — fonte única da verdade dos **31 tópicos oficiais + 9 DLTs** e envelope JSON.
- [**`docs/03-REQUISITOS-PORTAL-B2B-v1.0.md`**](docs/03-REQUISITOS-PORTAL-B2B-v1.0.md) — especificação oficial de requisitos (v1.1).
- [**`docs/JURISDICAO-INFRA-E-DEMARCACAO-REQUISITOS.md`**](docs/JURISDICAO-INFRA-E-DEMARCACAO-REQUISITOS.md) — demarcação formal de responsabilidade dos 122 requisitos e 14 CAs.
- [**`docs/grupos_trabalho.md`**](docs/grupos_trabalho.md) — integrantes e repositórios oficiais dos 9 grupos.

### Guias Práticos para as Equipes (Deploy e Observabilidade na AWS)
- [**`docs/GUIA-DEPLOY-GRUPOS.md`**](docs/GUIA-DEPLOY-GRUPOS.md) — deploy automático dos microsserviços (ECR + Trivy + Rolling Update via SSM).
- [**`docs/GUIA-DEPLOY-FRONTEND.md`**](docs/GUIA-DEPLOY-FRONTEND.md) — deploy automático do front-end unificado (`frontends`).
- [**`docs/GUIA-DEPLOY-BANCO.md`**](docs/GUIA-DEPLOY-BANCO.md) — deploy automático de migrations SQL (`zzMaverick/BDSD`) no Amazon RDS PostgreSQL 17.
- [**`docs/GUIA-ACESSO-RDS-DBA.md`**](docs/GUIA-ACESSO-RDS-DBA.md) — acesso direto ao Amazon RDS PostgreSQL 17 via túnel SSM (DBeaver, pgAdmin, `psql`, PITR).
- [**`docs/GUIA-OBSERVABILIDADE-GRUPOS.md`**](docs/GUIA-OBSERVABILIDADE-GRUPOS.md) — logs JSON em `stdout`, `/metrics` Prometheus e OpenTelemetry → AWS X-Ray.

### Infraestrutura AWS, Terraform e Operação (Equipe de Infraestrutura)
- [**`docs/arquitetura-aws.md`**](docs/arquitetura-aws.md) — arquitetura de referência na AWS, ADRs, custos e runbook DR/RTO.
- [**`docs/EVIDENCIA-EXERCICIO-RTO-hml.md`**](docs/EVIDENCIA-EXERCICIO-RTO-hml.md) — evidência real do exercício DR/RTO em `hml` (`51,60 min <= 60 min`, `RNF-37`).
- [**`docs/guia-iniciante-aws.md`**](docs/guia-iniciante-aws.md) — passo a passo de operação AWS/Terraform e controle de custos.
- [**`terraform/README.md`**](terraform/README.md) — catálogo dos 11 módulos Terraform e comandos de `plan`/`apply`.
- [**`scripts/README.md`**](scripts/README.md) — catálogo completo dos 17 scripts locais e AWS.
- [**`checklist_producao.txt`**](checklist_producao.txt) — roteiro de virada de `integracao` para HA/produção e checklist final.
- [**`docs/PLANO-INTEGRACAO-RDS-BDSD.md`**](docs/PLANO-INTEGRACAO-RDS-BDSD.md) — registro histórico da migração PG 17 + automação `BDSD`.

> [!NOTE]
> **Para os grupos de desenvolvimento:** a pasta `terraform/` é mantida exclusivamente pela **Equipe de Infraestrutura** para provisionar `integracao`, `hml` e `prod`. Vocês não precisam instalar Terraform nem alterar arquivos em `terraform/`.

---

## 8. Suporte da Equipe de Infraestrutura

Qualquer dúvida sobre rede, portas, permissões de banco, Redpanda ou pipelines AWS, contate a **Equipe de Infraestrutura**:
- **Pedro Cardoso da Mata**
- **Antoniel Brito Andrade**
- **Flaelisnanda Oliveira dos Santos Dacio**

*Bom desenvolvimento a todos os grupos!*
