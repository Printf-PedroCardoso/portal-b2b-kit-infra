# RELATÓRIO TÉCNICO — INFRAESTRUTURA E DEVOPS
## Projeto Integrado: Portal B2B Distribuído

| Campo | Informação |
|---|---|
| **Disciplina** | Sistemas Distribuídos — 2026 |
| **Atividade** | Entrega Final — Atividades do Portal B2B (Prazo: 18/12/2026 às 22:00) |
| **Grupo Responsável** | Grupo 6 — Equipe de Infraestrutura e DevOps |
| **Componentes do Grupo** | **Pedro Cardoso da Mata**<br>**Antoniel Brito Andrade**<br>**Flaelisnanda Oliveira dos Santos Dacio** |
| **Repositório Oficial** | `https://github.com/Printf-PedroCardoso/portal-b2b-kit-infra` |
| **Ambiente em Nuvem** | Amazon Web Services (AWS) — Região `us-east-2` (Ohio) |
| **Data de Emissão** | 16 de dezembro de 2026 |

---

## 1. Sumário Executivo

Este relatório técnico apresenta, de forma detalhada e rastreável, a **especificação arquitetural**, os **desenhos da arquitetura**, a **descrição completa do trabalho implementado**, as **justificativas técnicas de todas as decisões adotadas (ADRs e desvios formais)**, as **evidências operacionais** e o **roteiro completo de reprodução simulada** produzidos pela **Equipe de Infraestrutura e DevOps** para o projeto **Portal B2B Distribuído**.

O Portal B2B Distribuído integra **9 grupos de trabalho** (Autenticação, Fornecimento/Produtos, Compra/Demanda, Mercado/Negociação/Pedidos, Logística/Transporte, Banco de Dados, UX/UI, Qualidade/QA e Infraestrutura), compostos por **9 microsserviços de domínio** (`:8101` a `:8109`), um **front-end unificado** com 7 subcaminhos, **banco relacional PostgreSQL 17**, **barramento de eventos compatível com Kafka (Redpanda)** e **cache Redis**. Coube à Equipe de Infraestrutura projetar, codificar (Infraestrutura como Código — IaC), automatizar, proteger, monitorar e sustentar tanto o **ambiente produtivo/integrado na AWS** quanto o **Kit de Integração Local (Docker Compose)** que permite a qualquer grupo — e ao professor avaliador — reproduzir toda a plataforma de forma simulada com um único comando.

### Principais Resultados Entregues
- **Infraestrutura AWS 100% como Código (Terraform):** 11 módulos reutilizáveis e 3 ambientes isolados (`integracao`, `hml` e `prod`), validados com `terraform fmt` e `terraform validate`, operando com estado remoto criptografado em **Amazon S3 + DynamoDB Lock**.
- **Alta Disponibilidade Ativo-Ativo Multi-AZ:** 2 instâncias EC2 `t3.large` (`app1` em `us-east-2a` e `app2` em `us-east-2b`) atrás de **Application Load Balancer (ALB)** com HTTPS (ACM), redirecionamento HTTP `301`, **AWS WAFv2**, `enforce_host_header = true` e **health check profundo** (`/health/ready` via `health-aggregator` com `HEALTH_STRICT_MODE=true`).
- **Mensageria Distribuída Resiliente (Topologia 2+1):** cluster **Redpanda v24.1.8** com 3 brokers (`rp-0` em `app1`, `rp-1` em `app2`, `rp-2` na EC2 dedicada `compute_msg`), quórum Raft (`33145`), **TLS + SASL/SCRAM-SHA-256**, **31 tópicos oficiais + 9 Dead Letter Topics (40 tópicos)** com fator de replicação `3` e `min.insync.replicas=2`, além de **Schema Registry embutido em modo `BACKWARD`** e **Redis 7.4.6 compartilhado** (`6379`) para denylist de tokens JWT.
- **Banco de Dados Gerenciado e Integração com Equipe de BD:** **Amazon RDS PostgreSQL 17 Multi-AZ** (`db.t4g.medium`, `rds.force_ssl=1`, criptografia KMS, backup automático de 7 dias com PITR e rotação automática de credenciais ≤ 90 dias), com segregação estrita de roles (`portal_admin`, `portal_ddl`, 9x `svc_*`), acesso DBA exclusivo via túnel SSM e esteira automatizada de migrations conectada ao repositório `zzMaverick/BDSD`.
- **Segurança em Profundidade (Zero Trust):** porta 22 (SSH) bloqueada em 100% dos Security Groups, acesso exclusivo via **AWS SSM Session Manager**, IAM de privilégio mínimo sem chaves estáticas nas EC2, **AWS Secrets Manager** com segregação de arquivos `.env`/`.env.usuarios`/`.env.admin` (`chmod 600`), 18 repositórios **Amazon ECR** imutáveis com `scan_on_push`, além de **Gitleaks** e **Trivy (0 CRITICAL)** bloqueantes na esteira de CI/CD.
- **Observabilidade Unificada (3 Pilares):** logs estruturados JSON com `X-Correlation-Id`, métricas Prometheus/CloudWatch EMF e tracing distribuído OpenTelemetry (**AWS X-Ray** na nuvem; **Prometheus, Alertmanager, Grafana, Loki, Promtail e Jaeger** no ambiente simulado).
- **Recuperação de Desastres Comprovada (`RNF-37`):** exercício real de reconstrução total (`full-env`) executado em `hml` em `07/12/2026`, alcançando **RTO bruto de 51,60 minutos** (e ~25 minutos líquidos de provisionamento automatizado), abaixo da meta de **60 minutos** (`docs/EVIDENCIA-EXERCICIO-RTO-hml.md`).
- **Governança de Custos (`RES-03`, `INF-10`):** arquitetura ativa 24×7 estimada em **US$ 419,90/mês** (**16% abaixo do teto de US$ 500/mês**), protegida por **AWS Budgets** (alertas em 80% real e 100% projetado) e **EventBridge Scheduler** para desligamento noturno em `integracao`.

---

## 2. Escopo e Demarcação Formal de Jurisdição

O documento oficial de requisitos do Portal B2B (`docs/03-REQUISITOS-PORTAL-B2B-v1.0.md`) define **122 requisitos** e **14 Critérios Globais de Aceite (`CA-01` a `CA-14`)**. Para assegurar clareza organizacional e evitar sobreposição entre os 9 grupos, a Equipe de Infraestrutura formalizou a matriz completa de fronteiras em `docs/JURISDICAO-INFRA-E-DEMARCACAO-REQUISITOS.md`:

| Classificação quanto à Infraestrutura | Quantidade | Escopo Resumido |
|---|---:|---|
| **Exclusivos da Infraestrutura** | **45** | `RFI-01..07`, `RFI-10..11`, `RFI-13.1..16`, `INF-01..12`, `RNF-01..04`, `RNF-14`, `RNF-16`, `RNF-19`, `RNF-21..23`, `RNF-29..30`, `RNF-33`, `RNF-35..37`, `RNF-41`, `RNF-43`, `CT-E09` |
| **Compartilhados (Interface Infra ↔ Grupos)** | **18** | `RF-15`, `RFI-12`, `RNF-05..09`, `RNF-11`, `RNF-20`, `RNF-25`, `RNF-26`, `RNF-28`, `RNF-31`, `RNF-32`, `RNF-34`, `RNF-42`, `CT-A07`, `CT-E07` |
| **Fora da Jurisdição da Infraestrutura** | **59** | Regras de negócio dos 9 microsserviços (`RF-*`), modelagem/DDL/RLS/backup de BD (`zzMaverick/BDSD`), implementação JWT/RBAC/LGPD (`Identity-Service`), front-end React/Vite (`portal-b2b-UI-UX`) e medição independente/k6 (QA) |
| **Total do Projeto** | **122** | 21 RF + 21 RFI + 12 INF + 8 SW + 43 RNF + 17 CT (+ 14 CA avaliados de forma independente pela equipe de QA) |

> **Nota sobre o papel do Kit de Integração:** os 9 boilerplates FastAPI em `services/*-service/`, os scripts de bootstrap em `database/` e as páginas base em `frontends/` existem neste repositório como **aceleradores de simulação local e smoke tests da borda**, garantindo que a infraestrutura seja 100% testável e reproduzível de forma independente sem usurpar a propriedade dos domínios dos demais grupos.

---

## 3. Descrição Detalhada do Trabalho Realizado

### 3.1 Infraestrutura como Código (Terraform AWS — 11 Módulos e 3 Ambientes)
Toda a infraestrutura em nuvem foi declarada em Terraform (`>= 1.7.0`, providers `aws ~> 5.0`, `random ~> 3.5`, `tls ~> 4.0`) em `terraform/`, organizada em **11 módulos desacoplados** e **3 ambientes parametrizados** (`envs/integracao`, `envs/hml`, `envs/prod`), com tags padrão obrigatórias (`Projeto`, `Ambiente`, `Responsavel`) aplicadas via `default_tags`:

| Módulo Terraform | Recursos Provisionados | Requisitos Atendidos |
|---|---|---|
| `modules/network` | VPC `10.0.0.0/16`, Internet Gateway, 1 NAT Gateway + EIP (`PA-01`), **7 subnets em 2 AZs** (`10.0.1.0/24`, `10.0.2.0/24` públicas; `10.0.10.0/24`, `10.0.11.0/24` app; `10.0.20.0/24` msg; `10.0.30.0/24`, `10.0.31.0/24` db) e route tables | `INF-01` |
| `modules/security` | 4 Security Groups (`alb_sg`, `app_sg`, `msg_sg`, `rds_sg`) com portas explícitas e **zero porta 22**; IAM Instance Profile das EC2 sem chaves estáticas; usuário `ci-deployer` (`ci_cd.tf`); grupo e políticas de acesso DBA via SSM (`dba.tf`) | `INF-02`, `INF-07`, `INF-08` |
| `modules/alb` | Application Load Balancer público Multi-AZ, Target Group `:8080` com health check `/health/ready` (`interval=5s`, `unhealthy_threshold=3`), listener HTTP `80 → 301 HTTPS 443`, listener HTTPS `443` com ACM e `enforce_host_header=true`, **AWS WAFv2** (`CommonRuleSet` + `KnownBadInputsRuleSet`) e registro Route 53 condicional | `INF-03`, `RNF-02`, `RNF-05`, `RNF-16`, `RNF-22` |
| `modules/compute_app` | 2 instâncias EC2 `t3.large` (Ubuntu 22.04 via SSM Parameter Store), distribuídas em `us-east-2a` (`app1`) e `us-east-2b` (`app2`), volumes EBS `gp3` 50 GB criptografados por KMS, **IMDSv2 obrigatório com `http_put_response_hop_limit = 2`**, bootstrap via `user_data_app.sh` e anexo ao Target Group | `INF-04`, `INF-12`, `RNF-01`, `RNF-04` |
| `modules/compute_msg` | 1 instância EC2 `t3.large` em subnet privada de mensageria (`10.0.20.0/24`), EBS `gp3` 50 GB KMS, IMDSv2 (`hop_limit=2`), bootstrap `user_data_msg.sh` para **Redpanda `rp-2`**, **Schema Registry**, **Redis 7.4.6** e timer `ConsumerLag` | `INF-05`, `INF-12` |
| `modules/rds` | **Amazon RDS PostgreSQL 17** (`db.t4g.medium`, `engine_version="17"`, parameter group `postgres17` com `rds.force_ssl=1`), **Multi-AZ ativo**, `publicly_accessible=false`, storage `gp3` 50–200 GB criptografado por KMS, backup automático de 7 dias e PITR | `INF-06`, `RNF-20`, `RNF-38`, `RNF-39` |
| `modules/secrets` | 5 segredos no AWS Secrets Manager (`database`, `auth-jwt`, `redpanda`, `redis`, `usuarios-email`) por ambiente + Lambda e agendamento de **rotação automática do RDS ≤ 90 dias** (`enable_rds_rotation = true`) | `RNF-19`, `RNF-25`, `RES-13` |
| `modules/observability` | Chave AWS KMS dedicada com *key policy* para CloudWatch Logs; **4 Log Groups criptografados com retenção de 30 dias** (`/apps`, `/redpanda`, `/rds`, `/rds-rotator`); tópico Amazon SNS; **3 Alarmes** (`UnHealthyHostCount >= 1`, `DatabaseConnections > 80`, `ConsumerLag > 1000`); **Dashboard CloudWatch de 12 widgets** | `RNF-29` a `RNF-36` |
| `modules/ecr` | **18 repositórios Amazon ECR** (`gateway`, `frontends`, 9 microsserviços e 7 repositórios `frontend-*`) com `image_tag_mutability = "IMMUTABLE"`, `scan_on_push = true` e política de lifecycle retendo as últimas 30 imagens | `INF-09`, `RNF-26`, `RNF-28` |
| `modules/budgets` | Orçamento mensal de **US$ 500** com alertas por e-mail ao atingir **80% do gasto real** (US$ 400) e **100% do gasto projetado** | `INF-10`, `RES-03` |
| `modules/scheduler` | Agendamento via **AWS EventBridge Scheduler** em `integracao` (stop às `00:00 BRT`; start de RDS+`msg` às `09:50 BRT` e `app1`+`app2` às `09:58 BRT`), garantindo economia sem perder a configuração HA | `INF-10`, `RES-03` |

O estado do Terraform no ambiente `integracao` utiliza backend remoto em **Amazon S3 criptografado e versionado** (`portal-b2b-terraform-state-integracao`) com bloqueio concorrente em **Amazon DynamoDB** (`portal-b2b-terraform-locks-integracao`), provisionado via `scripts/aws-bootstrap-tfstate.sh`.

### 3.2 Camada de Borda, Gateway Reverso e Health Check Profundo
A borda combina o **ALB gerenciado** (terminação TLS 1.2/1.3, HTTP→HTTPS `301`, WAFv2 e restrição do cabeçalho `Host`) com o **Gateway Nginx** (`nginx:1.30-alpine`, build multi-stage **non-root** em `gateway/Dockerfile`) rodando em `app1` e `app2` na porta `8080` (e em `8080/8443` no ambiente local):
- **Roteamento unificado:** encaminha todos os 9 prefixos `/api/v1/*` (incluindo rotas específicas do Identity-Service como `/api/v1/auth/`, `/api/v1/tenants`, `/api/v1/users/`, `/api/v1/economic-groups`, `/api/v1/platform/` e `/.well-known/jwks.json`) para as portas `8101` a `8109`, e os 7 subcaminhos de front-ends (`/usuarios/`, `/produtos/`, `/fornecimentos/`, `/demanda/`, `/negociacao/`, `/pedidos/`, `/logistica/`, com redirect `301` para barra final) para o container `frontends`.
- **Proteção L7 e cabeçalhos de segurança:** extração do IP real do cliente via `X-Forwarded-For` confiando apenas no CIDR da VPC (`10.0.0.0/16`), **rate limiting real de 100 req/s por IP com burst 50 → HTTP `429`** (`RNF-23`), **limite de corpo HTTP de 1 MB → HTTP `413`** (`RNF-11`), timeout de `30s` (`CT-A07`), cabeçalhos `X-Content-Type-Options: nosniff`, `X-Frame-Options: SAMEORIGIN`, `Referrer-Policy`, `Permissions-Policy` e `Strict-Transport-Security` (condicional a HTTPS), além de CORS restrito sem curinga para o Identity-Service (`gateway/cors_identity_*.conf`).
- **Rastreabilidade:** gera ou preserva `X-Correlation-Id` em toda requisição e devolve `X-Correlation-Id`, `X-Served-By` (identificando `app1` ou `app2`) e `X-Service-Name`.
- **Health Check Profundo Sanitizado (`gateway/healthcheck/app.py`):** o serviço sidecar `health-aggregator` (`:8089`) valida simultaneamente conectividade com **RDS PostgreSQL**, quórum de brokers **Redpanda** e saúde dos **9 microsserviços** da instância quando `HEALTH_STRICT_MODE=true`. Em caso de falha de qualquer dependência crítica, devolve HTTP `503`, fazendo o ALB retirar a instância defeituosa em **≤ 15 s** (3 probes × 5 s) sem gerar erros `5xx` ao cliente. Na borda pública, detalhes internos de infraestrutura (IPs/hostnames) são sanitizados (`HEALTH_EXPOSE_DETAILS=false`) para evitar vazamento de topologia.

### 3.3 Barramento de Mensageria Redpanda (2+1) e Redis Compartilhado
- **Cluster Redpanda v24.1.8:** 3 brokers (`rp-0` na `app1`, `rp-1` na `app2` e `rp-2` na EC2 dedicada `compute_msg`) configurados via `scripts/aws-setup-redpanda-cluster.sh` (AWS) e `docker-compose.yml` + `scripts/gen_certs.sh` (local), formando quórum Raft majoritário (2 de 3) na porta `33145`.
- **Segurança obrigatória:** toda comunicação Kafka na porta `19092` exige **TLS + SASL/SCRAM-SHA-256** (conexões sem TLS/SASL são recusadas). Os certificados da CA e truststore PKCS#12 do Kafka UI são gerados e distribuídos de forma controlada.
- **Catálogo de 40 Tópicos (`CONTRACTS.md` e `scripts/init_topics.sh`):**
  - **31 tópicos oficiais** (3 partições, fator de replicação `3`, `min.insync.replicas=2`, `max.message.bytes=262144` = 256 KB): os 15 tópicos core de negócio (`CT-E09`), 6 tópicos de governança/estado do Identity-Service (sendo `empresa_atualizada` e `usuario_atualizado` com `cleanup.policy=compact`), 4 de Logística/Transporte, 4 de Fornecimento/Produtos, 1 de Compra/Demanda (`demanda_cancelada`) e 1 de Negociação/Pedidos (`pedido_temporario_solicitado`).
  - **9 Dead Letter Topics** (`<servico>.dlt`, 1 partição, RF=3, retenção estendida de **14 dias** = `1209600000 ms`, vs. **7 dias** nos tópicos regulares).
  - **Schema Registry embutido** na porta `18081` configurado em modo de compatibilidade **`BACKWARD`** (`CT-E07`).
- **Redis Compartilhado (`redis:7.4.6-alpine`):** hospedado na EC2 `compute_msg` (`:6379`, AOF habilitado, `maxmemory 256mb`, política `volatile-lru`, senha no Secrets Manager), compartilhado entre `app1` e `app2` para manter a denylist de revogação imediata de tokens JWT do `usuarios-service`.

### 3.4 Banco de Dados (Amazon RDS PostgreSQL 17 Multi-AZ) e Integração com BD
- Provisionamento de **Amazon RDS PostgreSQL 17 Multi-AZ** (`db.t4g.medium`, storage `gp3` 50–200 GB criptografado, `rds.force_ssl=1`, backup automático 7 dias + PITR) com banco lógico `portal_b2b`.
- **Segregação de privilégios (`RFI-09.1` a `RFI-09.3`):**
  - `portal_admin`: restrita a tarefas administrativas, armazenada exclusivamente em `/opt/portal-b2b/.env.admin` (`chmod 600`), **nunca exposta aos containers dos microsserviços**.
  - `portal_ddl`: exclusiva para o pipeline de migrations SQL.
  - **9 roles DML (`svc_usuarios` a `svc_transportadoras`)**: uma por serviço, sem privilégios DDL em runtime (`AUTO_MIGRATE=false`), com pool limitado a `DB_POOL_MAX=5` por instância (máximo teórico de `9 × 2 × 5 = 90` conexões, abaixo do teto de 100 conexões do RDS).
- **Automação de Migrations e Acesso DBA:**
  - `scripts/aws-init-rds.sh` e `scripts/aws-migrate-rds.sh` (acionáveis pelo workflow `docs/templates/deploy-banco-bdsd.yml` no repositório `zzMaverick/BDSD`) adquirem lock exclusivo (`flock`), baixam o commit exato do repositório de BD, aplicam migrations versionadas com validação `SHA-256` em `public.schema_migrations` e reaplicam permissões das roles `svc_*` preservando regras de RLS e restrições por coluna.
  - O módulo `terraform/modules/security/dba.tf` + guia `docs/GUIA-ACESSO-RDS-DBA.md` concedem aos integrantes da Equipe de BD acesso direto ao RDS via **túnel SSM (`AWS-StartPortForwardingSessionToRemoteHost`)** sem nunca expor o RDS à internet pública.

### 3.5 Segurança em Profundidade e Segregação Operacional
- **Zero SSH:** nenhuma regra de Security Group permite porta 22 e nenhuma instância EC2 possui `key_name`. Todo gerenciamento remoto, deploy e port-forwarding passa pelo **AWS Systems Manager Session Manager** com auditoria IAM.
- **Segregação de Segredos nas EC2 (`scripts/aws-sync-env.sh`):** os 5 segredos do AWS Secrets Manager são sincronizados em runtime em 3 arquivos distintos com permissão `chmod 600`:
  1. `/opt/portal-b2b/.env`: variáveis dos microsserviços (sem `DB_ADMIN_*` e sem chaves privadas RSA).
  2. `/opt/portal-b2b/.env.usuarios`: exclusivo do `usuarios-service` (chave RSA PEM multilinha, `JWT_KEY_ID`, `RESEND_API_KEY`, configurações de reset de senha).
  3. `/opt/portal-b2b/.env.admin`: exclusivo das ferramentas administrativas (`docker-compose.admin.aws.yml`).
- **Ferramentas Administrativas Blindadas (`RNF-21`, `CA-08`):** PgAdmin 4 (`5050`), Kafka UI (`8090`, com login obrigatório e TLS/SASL) e Uptime Kuma (`3001`) escutam estritamente em `127.0.0.1` tanto no kit local quanto na EC2 `app1` (acessadas na AWS exclusivamente via túnel SSM).
- **Segurança de Cadeia de Suprimentos:** tags `:latest` proibidas em todos os arquivos Compose (`RNF-28`), repositórios ECR imutáveis com `scan_on_push = true`, varredura **Gitleaks v8.21.2** (zero credenciais no Git) e **Trivy (0 vulnerabilidades CRITICAL)** obrigatórias antes de qualquer deploy.

### 3.6 Observabilidade Unificada (AWS e Local)
- **Logs:** todos os containers emitem logs JSON estruturados em `stdout`/`stderr` contendo `timestamp`, `level`, `service`, `correlationId` e `message`. Na AWS, enviados pelo driver Docker `awslogs` para 4 CloudWatch Log Groups criptografados com KMS e retenção exata de **30 dias** (`RNF-36`). No ambiente local, coletados pelo **Promtail** e indexados no **Loki**.
- **Métricas:** na AWS, o **CloudWatch Agent** coleta métricas de sistema (CPU, RAM, disco e interface `ens5`), o sidecar **ADOT Collector (`v0.40.1`)** faz scrape dos endpoints `/metrics` dos 9 serviços convertendo-os para **CloudWatch Embedded Metric Format (EMF)** no namespace `PortalB2B/<env>`, e o timer `portal-b2b-kafka-lag.timer` (`scripts/aws-publish-kafka-lag.sh`) publica o `ConsumerLag` a cada 60 s no CloudWatch. No ambiente local, **Prometheus** realiza scrape a cada 15 s das 9 APIs e de 4 exporters (`cAdvisor`, `node-exporter`, `postgres-exporter`, `kafka-exporter`), alimentando **Alertmanager** (`observabilidade/alerts.yml`) e **Grafana** com dashboard pronto (`portal-b2b-overview.json`).
- **Traces Distribuídos:** propagação de contexto W3C (`traceparent`) via HTTP e cabeçalhos Kafka, enviados via OTLP/HTTP (`:4318`) ao **ADOT Collector → AWS X-Ray** na nuvem e ao **Jaeger** (`127.0.0.1:16686`) localmente.

### 3.7 CI/CD, Automação Operacional e Templates para os Grupos
- **`.github/workflows/deploy-infra.yml`:** executa Gitleaks, `scripts/infra-check.sh`, build do Gateway e `health-aggregator`, Trivy Scan (0 CRITICAL) e **rolling update sequencial via SSM (`app1 → valida /health/ready == 200 → app2`)** com `concurrency` lock para evitar corridas entre deploys.
- **`.github/workflows/schedule-stop-start.yml`:** controle manual/agendado de start/stop das EC2 e RDS na AWS.
- **Templates padronizados para as demais equipes (`docs/templates/`):** `deploy-microservico.yml` (usado pelos grupos de domínio e UX/UI para build, Trivy, push no ECR e rolling update `app1 → app2` via `scripts/aws-deploy-service.sh`) e `deploy-banco-bdsd.yml` (usado pela Equipe de BD para aplicar migrations via SSM).
- **17 Scripts Operacionais + `Makefile` (`scripts/README.md`):** incluindo `aws-ops.sh` (CLI centralizado de operação via SSM e GitHub Actions), `aws-demo-tests.sh` (suíte de validação ao vivo na AWS cobrindo borda, rate limit 429, payload 413, Redpanda 3 brokers, segurança e failover), `deploy.sh`, `rolling_update.sh` e `infra-check.sh`.

### 3.8 Continuidade de Negócios e Evidência Real do Exercício de DR/RTO
Para comprovar objetivamente o requisito **`RNF-37` (RTO ≤ 60 min)** seguindo a ordem estrita do runbook (`Rede → RDS → Redpanda/Redis → Aplicações → ALB /health/ready`), foi criado o script `scripts/aws-rto-exercise.sh` e executado um exercício real em modo `full-env` (criação completa do ambiente `hml` do zero) em **07/12/2026**:

| Fase do Runbook | Início (UTC) | Fim (UTC) | Evidência Real AWS (`us-east-2`) |
|---|---|---|---|
| **T1 — Rede, Segurança, Segredos e KMS** | `14:52:00Z` | `15:10:55Z` | VPC `vpc-019e51ef7a478f900`, NAT GW, SGs sem SSH, KMS e Secrets Manager com rotação 90d |
| **T2 — RDS PostgreSQL 17 Multi-AZ** | `14:52:32Z` | `15:09:43Z` | `portal-b2b-hml-rds` provisionado em `17m11s` (`MultiAZ=True`, criptografado, `rds.force_ssl=1`) |
| **T3 — Mensageria (`msg` + Redpanda + Redis)** | `15:10:55Z` | `15:43:13Z` | EC2 `msg-rp2` SSM Online, Redis `:6379` e Redpanda `:19092`/`:18081` operacionais |
| **T4 — Borda ALB/WAF e Aplicações (`app1`/`app2`)** | `15:15:21Z` | `15:30:00Z` | ALB + WAFv2 + EC2 `app1`/`app2` bootstrapped via SSM com ADOT, `health-aggregator` e Gateway |
| **T5 — Validação Final (`/health/ready`)** | `15:43:26Z` | `15:43:36Z` | `GET /health/ready` retornou **`HTTP 200`** (`X-Served-By: app1`, `latencyMs: 1.99`, `database: UP`, `redpanda: UP`) |

- **RTO Bruto Medido (incluindo 5 correções de IaC/script aplicadas durante o exercício):** **51,60 minutos (3.096 s)** — **APROVADO** (meta ≤ 60 min).
- **Tempo Líquido de Provisionamento Automatizado:** **~25 minutos**.
- **Melhorias incorporadas ao repositório a partir do exercício:** isolamento de `create_ecr = false` em `hml`, correção de *race condition* `depends_on` na rotação RDS em `modules/secrets/main.tf`, encapsulamento `base64 | bash` para compatibilidade SSM/Ubuntu `dash`, ajuste de permissões/listener Redpanda (`chown 101:101`) e parametrização `app_instance_type` em `hml` respeitando a cota de vCPU da conta AWS. Ao final, `hml` foi destruído integralmente com `terraform destroy` sem afetar `integracao`.

---

## 4. Justificativas Técnicas das Decisões Arquiteturais

### 4.1 Architecture Decision Records (ADRs 01 a 08)

| ADR | Decisão Adotada | Alternativas Descartadas | Justificativa Técnica e Trade-offs |
|---|---|---|---|
| **ADR-01** | **Docker Compose em EC2 Ubuntu 22.04 LTS** | Amazon EKS; Amazon ECS Fargate | EKS adiciona custo fixo de ~US$ 73/mês só no control plane + complexidade de operadores; Fargate para 28+ containers contínuos ultrapassaria US$ 400/mês apenas em computação (violando `RES-03`). Docker Compose em `t3.large` mantém custo previsível, **paridade 1:1 entre PoC local e AWS** e operação simples. *Trade-off:* exige scripts próprios de rolling update (`aws-deploy-service.sh`, `rolling_update.sh`), já entregues. |
| **ADR-02** | **Redpanda v24.1.8 (C++) autogerenciado** | Amazon MSK; Apache Kafka JVM | Amazon MSK com 3 brokers custaria US$ 250–350/mês, inviabilizando o teto de US$ 500; Kafka JVM exige alta RAM e ZooKeeper/KRaft pesado. Redpanda é escrito em C++ sem JVM, oferece compatibilidade 100% Kafka API, Raft nativo e **Schema Registry embutido** na porta `18081` sem custo de licença. |
| **ADR-03** | **Topologia Redpanda Híbrida 2+1 (`app1` + `app2` + `msg`)** | 3 instâncias EC2 dedicadas para mensageria; broker único | Broker único violaria tolerância a falhas (`CA-04`, `RNF-42`); 3 EC2 exclusivas adicionariam ~US$ 120/mês. Co-hospedar `rp-0` (`app1`) e `rp-1` (`app2`) com `rp-2` dedicado em `compute_msg` fecha o **quórum Raft de 3 nós** com RF=3 e `min.insync.replicas=2`, tolerando a perda de qualquer VM individual com menor custo. *Mitigação:* `mem_limit: 1024m` para conter consumo de RAM em `app1`/`app2`. |
| **ADR-04** | **Amazon RDS PostgreSQL 17 Multi-AZ (`db.t4g.medium`)** | PostgreSQL manual em EC2 (Patroni); Amazon Aurora | PostgreSQL em EC2 aumenta risco operacional em failover/backup; Aurora eleva custos de I/O e instância mínima. RDS Multi-AZ Graviton2 fornece replicação síncrona física entre AZs, failover DNS automático em ~30–60 s, PITR nativo (`RPO ≤ 5 min`), backups de 7 dias e criptografia KMS por ~US$ 106,58/mês. |
| **ADR-05** | **Banco lógico único `portal_b2b` + Roles segregadas + Jurisdição BD (`BDSD`)** | 9 instâncias RDS separadas; superuser compartilhado | 9 RDS seriam financeira e operacionalmente inviáveis; superuser compartilhado violaria isolamento de domínios. Um banco lógico único com 9 roles DML (`svc_*`), `portal_ddl` exclusivo de migrations e `portal_admin` segregado garante segurança de privilégio mínimo, controle estrito de conexões (≤ 90 de 100) e autonomia total de modelagem para a Equipe de BD. |
| **ADR-06** | **Borda híbrida ALB (TLS/WAF) + Gateway Nginx + `health-aggregator`** | Nginx público direto em EC2; API Gateway gerenciado | Nginx direto em EC2 exigiria IP público na camada de app e gestão manual de certificados; API Gateway aumentaria acoplamento proprietário. O ALB entrega HTTPS gerenciado (ACM), WAFv2 e failover Multi-AZ automático, enquanto o Nginx interno mantém paridade com o ambiente local (roteamento `/api/v1/*`, 7 front-ends, rate limit `429`, payload `413`, `X-Correlation-Id`) e delega o health check profundo ao `health-aggregator`. |
| **ADR-07** | **AWS SSM Session Manager (Zero SSH / Sem Bastion Host)** | Bastion host público com SSH porta 22 | Bastion host amplia superfície de ataque, exige rotação de chaves `.pem` e custa mais uma EC2. O SSM Session Manager permite sessões shell e encaminhamento de portas (PgAdmin, Kafka UI, Uptime Kuma e túnel RDS para DBAs) autenticados via IAM e auditáveis sem abrir porta 22 em nenhum Security Group. |
| **ADR-08** | **Redis 7.4.6 compartilhado na EC2 `compute_msg`** | Redis local em `app1`; Amazon ElastiCache | Redis local em `app1` quebraria a consistência da denylist JWT no logout em ativo-ativo (`app1`/`app2`) e violaria `RNF-04` na queda de `app1`. ElastiCache pressionaria o teto de US$ 500. Executar Redis (`256 MB`, AOF, senha no Secrets Manager) em `compute_msg` tem custo adicional zero, sobrevive à queda de `app1` ou `app2` e isola a porta `6379` apenas para `app_sg`. *Trade-off aceito:* queda de `compute_msg` é mitigada pelo TTL curto de 15 min dos access tokens (`RNF-17`). |

### 4.2 Justificativa de Decisões Operacionais e Desvios Formais Documentados
1. **Região `us-east-2` (Ohio) em vez de `us-east-1` (`RES-02`):** imposta por restrição de *Service Control Policy* (SCP) da conta AWS acadêmica. Mantém a **mesma tabela de preços** de `us-east-1`, com AZs derivadas dinamicamente no Terraform (`us-east-2a` e `us-east-2b`), preservando portabilidade.
2. **Atualização para PostgreSQL 17 (local e RDS):** adotada para 100% de paridade com a modelagem física e recursos do repositório `zzMaverick/BDSD`, evitando divergências de sintaxe ou comportamento entre local e nuvem.
3. **Expansão de 15 para 31 tópicos oficiais (+ 9 DLTs = 40 tópicos):** os 15 tópicos originais de `CT-E09` foram preservados integralmente e acrescidos de 16 tópicos solicitados formalmente via issues pelas equipes produtoras (`#2`, `#3`, `#5`, `#8`, `#9`, `#10`, `#15`, `#20`), incluindo `cleanup.policy=compact` em `empresa_atualizada` e `usuario_atualizado` para permitir reconstrução de estado por serviços consumidores.
4. **NAT Gateway único (`PA-01`):** provisionado em `us-east-2a` para economizar ~US$ 42/mês e garantir folga de 16% abaixo do teto de US$ 500/mês. O módulo `network` permite ativação de um segundo NAT Gateway caso o orçamento de produção seja expandido.
5. **DNS externo (`portal-b2b.printf-pedro.com.br`) + Route 53 opcional:** elimina custo fixo de Hosted Zone em `integracao`, mantendo certificado ACM válido e suporte condicional a `aws_route53_record` em `modules/alb` quando `route53_zone_id` for fornecido.
6. **IMDSv2 com `http_put_response_hop_limit = 2`:** exigido porque o container **ADOT Collector** (em rede bridge Docker) precisa de 2 saltos para obter credenciais temporárias da IAM Role da EC2 ao exportar métricas EMF e traces X-Ray, mantendo a obrigatoriedade do IMDSv2 contra SSRF.
7. **Sanitização de `/health/ready` e `enforce_host_header = true`:** endurecimento de segurança aplicado na borda para recusar acesso pelo DNS cru do ALB (`HTTP 403`) e impedir que consultas externas exponham nomes internos de hosts RDS/Redpanda.

---

## 5. Desenhos da Arquitetura

Todos os desenhos arquiteturais acompanham este pacote em formato **vetorial SVG de alta resolução** (além de um **visualizador HTML interativo** pronto para impressão/PDF e os **códigos-fonte Mermaid editáveis**) na pasta `desenhos-arquitetura/`:

1. **`desenhos-arquitetura/01-arquitetura-aws-infraestrutura.svg`** — Visão física e de rede Multi-AZ na AWS (`us-east-2`, VPC `10.0.0.0/16`, 7 subnets, WAFv2, ALB, IGW, NAT GW, EC2 `app1`/`app2`, EC2 `compute_msg` com Redpanda `rp-2` + Redis, RDS PostgreSQL 17 Multi-AZ e os 6 blocos de serviços gerenciados).
2. **`desenhos-arquitetura/02-arquitetura-local-simulada-poc.svg`** — Topologia completa da PoC local em Docker Compose (40 containers em `portal-net`, emulação da borda HTTPS/301, ativo-ativo `app1`+`app2` e extensão `app3`, PostgreSQL 17 primário/réplica, Redpanda 3x TLS/SASL, Redis, ferramentas admin em `127.0.0.1` e stack de observabilidade).
3. **`desenhos-arquitetura/03-fluxo-eventos-e-observabilidade.svg`** — Arquitetura do barramento Redpanda 2+1 (quórum Raft `33145`, 31 tópicos + 9 DLTs, Schema Registry `BACKWARD`) e pipeline unificado dos 3 pilares de observabilidade (AWS e Local).
4. **`desenhos-arquitetura/04-seguranca-e-cicd.svg`** — Matriz Zero Trust de defesa em 4 camadas (Borda, SGs sem SSH, IAM/Secrets Manager, Criptografia KMS/TLS) e esteira CI/CD GitHub Actions com Gitleaks, Trivy 0 CRITICAL, ECR imutável, Rolling Update SSM (`app1 → app2`) e resumo da evidência RTO.
5. **`desenhos-arquitetura/visualizar-diagramas.html`** — Painel único HTML para visualizar e imprimir os 4 diagramas em qualquer navegador sem internet.
6. **`desenhos-arquitetura/diagramas-mermaid.md`** — Código-fonte Mermaid de todos os diagramas, incluindo o **diagrama de sequência ponta a ponta do negócio B2B** e o **fluxograma do Runbook DR**.

---

## 6. Estimativa de Custos AWS, Análise de Riscos e Limites da Simulação

### 6.1 Resumo Orçamentário AWS (`us-east-2`, 730 h/mês — 24×7)

| Componente | Dimensionamento | Qtd | Custo Mensal Estimado (USD) |
|---|---|---:|---:|
| EC2 Aplicação (`app1` e `app2`) | `t3.large` (2 vCPU, 8 GB RAM) | 2 | US$ 121,48 |
| EC2 Mensageria (`rp-2` + Redis) | `t3.large` (2 vCPU, 8 GB RAM) | 1 | US$ 60,74 |
| Armazenamento EBS EC2 | `gp3` 50 GB KMS | 3 | US$ 12,00 |
| RDS PostgreSQL 17 Multi-AZ | `db.t4g.medium` + 50 GB `gp3` + 50 GB backups | 1 | US$ 122,83 |
| Application Load Balancer + WAFv2 | ALB + 1 LCU + Web ACL (2 regras gerenciadas) | 1 | US$ 35,50 |
| NAT Gateway + Transferência Egress | 1 NAT GW (`us-east-2a`, PA-01) + 100 GB egress | 1 | US$ 50,85 |
| Governança e Observabilidade | Secrets Manager (5), CloudWatch (10 GB/30d), ECR (20 GB) | — | US$ 16,50 |
| **TOTAL ESTIMADO (24×7)** | **Teto orçamentário (`RES-03`): US$ 500,00/mês** | — | **US$ 419,90 (margem de 16,0%)** |

*(Em `integracao`, o `module.scheduler` reduz ainda mais o custo real ao desligar EC2 e RDS fora do horário comercial.)*

### 6.2 Principais Riscos Técnicos e Mitigações Implementadas
- **R-01 (OOM em `t3.large` com 14 containers por nó):** mitigado com `mem_limit` explícito no `docker-compose.aws.yml` (`384m` por microsserviço, `1024m` Redpanda, `256m` ADOT, `128m` Gateway/Frontends, `96m` Health-Aggregator) e monitoramento no Dashboard CloudWatch.
- **R-02 (Esgotamento de conexões no PostgreSQL — limite 100):** mitigado com `DB_POOL_MAX=5` (máximo teórico de 90 conexões em 2 nós × 9 serviços) e alarme CloudWatch em `DatabaseConnections > 80`.
- **R-04 (Perda de quórum Raft no Redpanda):** mitigado pela distribuição física em 3 VMs (topologia 2+1) com volumes EBS `gp3` persistentes e `min.insync.replicas=2`.
- **R-05 (Vazamento de credenciais):** mitigado por `.gitignore` estrito, Gitleaks bloqueante no CI, zero chaves estáticas em EC2 e segregação `.env`/`.env.usuarios`/`.env.admin`.

### 6.3 Transparência Metodológica: O que a Simulação Local NÃO Comprova
Conforme documentado em `docs/arquitetura-aws.md` (Seção 11), a reprodução simulada em Docker Compose comprova toda a topologia lógica, roteamento, TLS/301, rate limit, payload limit, health check profundo, balanceamento ativo-ativo, failover de nós, rolling update, cluster Redpanda de 3 brokers TLS/SASL, 40 tópicos, Schema Registry e observabilidade. Contudo, aspectos físicos exclusivos da nuvem — como **latência inter-AZ real (0,8–2 ms)**, **comutação DNS do RDS Multi-AZ**, **IOPS/throttling físico de EBS gp3**, **assinaturas L7 do AWS WAFv2**, **rotação gerenciada ACM** e **credenciais temporárias IMDSv2/IAM** — são validados exclusivamente na infraestrutura real da AWS (como comprovado pelo exercício de RTO em `hml` e pelos testes de `scripts/aws-demo-tests.sh`).

---

## 7. Roteiro Completo de Reprodução Simulada (Para o Avaliador)

Todo o ambiente necessário para reproduzir de forma simulada o trabalho da Equipe de Infraestrutura está na raiz extraída deste pacote ZIP (**`infra-portal-b2b/`**).

### 7.1 Pré-requisitos
- **Docker Engine** e **Docker Compose v2** (`docker compose version`);
- `bash`, `curl` e `openssl` (padrão em Linux/macOS/WSL2);
- *(Opcional)* **Terraform ≥ 1.7.0** para validar a sintaxe e os módulos IaC localmente sem conta AWS;
- Recursos recomendados: **16 GB RAM e 4 vCPU** para a stack completa de 40 containers (ou **8 GB RAM** para subir apenas a infraestrutura base via `make infra-up`).

### 7.2 Passo 1 — Auditoria Estática Automatizada (IaC, Compose, Segurança e Tópicos)
```bash
cd infra-portal-b2b
bash ./scripts/infra-check.sh
```
**Resultado esperado:** `RESUMO: PASS=11 | FAIL=0` (validando `terraform fmt`, `terraform validate` em `integracao`, `hml` e `prod`, ausência de `:latest`, ausência de credenciais literais, rotação RDS ≤ 90d, 31 tópicos + 9 DLTs, `docker-compose.app3.yml` e redirects de front-ends).

### 7.3 Passo 2 — Inicialização Simulada Completa (1 Comando)
```bash
cd infra-portal-b2b
./scripts/deploy.sh
# Equivalente via Makefile: make deploy
```
Este comando executa toda a cadeia de bootstrap:
1. Cria `.env` a partir de `.env.example`;
2. Gera a autoridade certificadora (CA), certificados TLS e `truststore.p12` do Redpanda em `./certs/redpanda/` (`scripts/gen_certs.sh`);
3. Constrói e inicia os **40 containers** em `portal-net`:
   - `pg-primary` (`:5432`) e `pg-replica` (`:5433`) — PostgreSQL 17.6 em streaming replication com roles `svc_*`;
   - `rp-0`, `rp-1`, `rp-2` — Cluster Redpanda v24.1.8 com TLS + SASL/SCRAM-SHA-256 + Schema Registry (`:18081`);
   - `redis` (`:6379`) — Denylist de tokens;
   - `gateway` (`:8080` → `301` → `:8443` HTTPS) + `health-aggregator` (`:8089`) + `frontends`;
   - **18 containers de microsserviços em ativo-ativo** (`app1-*` e `app2-*`, portas `8101` a `8109`);
   - **3 ferramentas administrativas** em `127.0.0.1` (PgAdmin `:5050`, Kafka UI `:8090`, Uptime Kuma `:3001`);
   - **10 containers de observabilidade** (Prometheus `:9090`, Alertmanager `:9093`, Grafana `:3000`, Loki `:3100`, Promtail, Jaeger `:16686`, cAdvisor, node-exporter, postgres-exporter, kafka-exporter);
4. Executa `scripts/init_topics.sh`, criando os **31 tópicos oficiais + 9 DLTs** (RF=3, `min.insync.replicas=2`) e configurando o Schema Registry em `BACKWARD`;
5. Aguarda `/health/ready`, `/health/ready/app1` e `/health/ready/app2` retornarem HTTP `200`.

### 7.4 Passo 3 — Bateria de Validação Dinâmica e Provas de Resiliência
Com a stack no ar, execute as provas abaixo:

```bash
# 1. Suíte automatizada completa (estática + dinâmica: 301, TLS, balanceamento, 9 APIs, 7 fronts, 413, 429, Redpanda TLS/SASL)
bash ./scripts/infra-check.sh

# 2. Verificar redirect HTTP 301 -> HTTPS e cabeçalhos de segurança + correlationId
curl -i http://localhost:8080/health
curl -ki https://localhost:8443/health/ready

# 3. Comprovar balanceamento ativo-ativo (X-Served-By alternando entre app1 e app2)
for i in $(seq 1 10); do
  curl -skI https://localhost:8443/api/v1/produtos/health | grep -iE 'x-served-by|x-service-name|x-correlation-id'
done

# 4. Provar failover sem erro 5xx ao derrubar um serviço em app1 (app2 absorve 100%)
docker stop app1-produtos
curl -sk -o /dev/null -w "HTTP %{http_code}\n" https://localhost:8443/api/v1/produtos/health
docker start app1-produtos

# 5. Provar tolerância a falhas do cluster Redpanda (quórum 2/3 continua operacional sem rp-2)
docker stop portal-b2b-rp-2
docker exec portal-b2b-rp-0 rpk cluster info --brokers rp-0:9092 \
  --tls-enabled --tls-truststore /etc/redpanda/certs/ca.crt \
  --user admin --password "$(grep ^REDPANDA_SUPERUSER_PASSWORD= .env | cut -d= -f2)" \
  --sasl-mechanism SCRAM-SHA-256
docker start portal-b2b-rp-2

# 6. Provar Rolling Update zero-downtime (app1 -> valida /health/ready/app1 -> app2)
./scripts/rolling_update.sh 1.0.1

# 7. (Opcional) Provar escalabilidade horizontal adicionando a 3ª instância (app3 — RNF-14)
docker compose -f docker-compose.yml -f docker-compose.app3.yml up -d
```

### 7.5 Passo 4 — Inspeção Visual das Interfaces e Observabilidade Local
- **Front-ends via Gateway:** `https://localhost:8443/logistica/` (e `/usuarios/`, `/produtos/`, `/fornecimentos/`, `/demanda/`, `/negociacao/`, `/pedidos/`)
- **Grafana (Dashboard pronto):** `http://127.0.0.1:3000`
- **Prometheus / Alertmanager:** `http://127.0.0.1:9090` / `http://127.0.0.1:9093`
- **Jaeger (Tracing distribuído):** `http://127.0.0.1:16686`
- **Kafka UI (40 tópicos e mensagens):** `http://127.0.0.1:8090`
- **PgAdmin 4 (`pg-primary` e `pg-replica` pré-cadastrados):** `http://127.0.0.1:5050`
- **Uptime Kuma:** `http://127.0.0.1:3001`

### 7.6 Passo 5 — Validação do Terraform (Opcional, sem custo na AWS)
```bash
cd infra-portal-b2b/terraform/envs/integracao
terraform init -backend=false
terraform validate
```
*(Para provisionamento real em uma conta AWS, seguir `terraform/README.md` e `docs/guia-iniciante-aws.md`.)*

### 7.7 Encerramento Limpo
```bash
cd infra-portal-b2b
make down
```

---

## 8. Índice Completo das Especificações Incluídas no Pacote

| Artefato | Caminho no Pacote ZIP (`infra-portal-b2b/`) | Finalidade |
|---|---|---|
| **Relatório Técnico (MD / HTML)** | `RELATORIO-TECNICO-INFRAESTRUTURA.md` / `.html` | Relatório consolidado exigido na entrega |
| **Desenhos da Arquitetura (4 SVGs + HTML + Mermaid)** | `desenhos-arquitetura/` | Desenhos vetoriais AWS, Local, Eventos/Observabilidade e Segurança/CI-CD |
| **Especificação da Arquitetura AWS** | `docs/arquitetura-aws.md` | Arquitetura detalhada, ADRs, matriz de requisitos, custos, riscos, premissas e runbook DR |
| **Demarcação de Jurisdição (122 Requisitos)** | `docs/JURISDICAO-INFRA-E-DEMARCACAO-REQUISITOS.md` | Fronteira formal entre Infraestrutura e os demais 8 grupos |
| **Especificação de Requisitos v1.1** | `docs/03-REQUISITOS-PORTAL-B2B-v1.0.md` | Documento-base de requisitos do Portal B2B |
| **Evidência Real de RTO (DR)** | `docs/EVIDENCIA-EXERCICIO-RTO-hml.md` | Registro auditável do exercício `full-env` em `hml` (51,60 min ≤ 60 min) |
| **Catálogo de Eventos (40 Tópicos)** | `CONTRACTS.md` | Fonte única da verdade dos 31 tópicos + 9 DLTs + envelope JSON |
| **Diretrizes para os 9 Grupos** | `ORIENTACOES-ARQUITETURA-GRUPOS.md` | Manual unificado de arquitetura, banco, eventos, RBAC, LGPD e SLAs |
| **Guias Operacionais e de Deploy** | `docs/GUIA-*.md` | Guias de deploy (microsserviços, front-end, BD), acesso DBA via SSM e observabilidade |
| **Checklist de Produção e HA** | `checklist_producao.txt` | Estado real do ambiente `integracao` e roteiro de virada para `prod` |
| **Código IaC Terraform (11 Módulos)** | `terraform/` | Especificação executável completa dos recursos AWS |
| **Stack Simulada Local & AWS** | `docker-compose*.yml`, `gateway/`, `observabilidade/`, `scripts/`, `services/` | Ambiente 100% reproduzível localmente e scripts de operação AWS |

---

*Relatório elaborado e validado pela Equipe de Infraestrutura e DevOps — **Pedro Cardoso da Mata**, **Antoniel Brito Andrade** e **Flaelisnanda Oliveira dos Santos Dacio**.*
