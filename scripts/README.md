# Catálogo de Scripts — Infraestrutura Portal B2B

Índice completo dos **17 scripts** da pasta `scripts/`, onde cada um deve ser executado e para que serve.

> **Dica rápida no terminal:** rode `make help` na raiz do repositório para ver os atalhos de 1 linha (locais e AWS), ou `./scripts/aws-ops.sh --help` para os comandos de operação AWS.

---

## 1. Uso na Sua Máquina Local (PoC Docker Compose e Operação AWS)

| Script | Para que serve | Exemplo de uso |
|---|---|---|
| [`gen_certs.sh`](gen_certs.sh) | Gera a CA local e os certificados TLS (`ca.crt`, `node.crt`, `node.key`, `truststore.p12`) em `./certs/redpanda/` para o cluster Redpanda (`SASL_SSL`). | `./scripts/gen_certs.sh` *(ou `make certs`)* |
| [`init_topics.sh`](init_topics.sh) | Cria o superusuário SCRAM-SHA-256 (quando SASL ativo), cria/verifica os **30 tópicos oficiais + 9 DLTs (39 tópicos)** com RF=3, `min.insync.replicas=2`, retenção 7d/14d (e `cleanup.policy=compact` em `empresa_atualizada`), `max.message.bytes=262144` e configura o Schema Registry em modo `BACKWARD`. | `./scripts/init_topics.sh` *(ou `make init-topics`)* |
| [`deploy.sh`](deploy.sh) | Automatiza o deploy completo da PoC local: cria `.env` (se ausente), gera certs TLS, sobe `app1` + `app2` + observabilidade via Compose, cria os 30 tópicos e aguarda `/health/ready`, `/health/ready/app1` e `/health/ready/app2` retornarem HTTP `200`. | `./scripts/deploy.sh` *(ou `make deploy`)* |
| [`rolling_update.sh`](rolling_update.sh) | Executa rolling update local sem downtime (`app1` → valida `/health/ready/app1` e `/version` → `app2` → valida `/health/ready/app2` → `health-aggregator`). | `./scripts/rolling_update.sh 1.0.1` *(ou `make rolling-update VERSION=1.0.1`)* |
| [`infra-check.sh`](infra-check.sh) | Executa verificações estáticas (`terraform fmt/validate`, ausência de `:latest`, ausência de segredos literais, `gitleaks`, regras de compose/topics) e dinâmicas (HTTP 301, `/health/ready`, 9 APIs, 7 front-ends, balanceamento, limite 1 MB → 413, rate limit → 429, TLS/SASL no Redpanda). | `./scripts/infra-check.sh` *(ou `make infra-check`)* |
| [`aws-ops.sh`](aws-ops.sh) | CLI rápido de operação AWS via SSM e GitHub Actions: abre sessão shell em `app1`/`app2`/`msg`, exibe status (EC2 + SSM + RDS), lista containers em tabela compacta (`ps`), valida toda a infra (`check`), atualiza Secrets nos 8 repos (`gh-secrets`), dispara e monitora workflows de deploy (`gh-deploy`/`gh-runs`), coleta logs e gerencia migrations do RDS. | `./scripts/aws-ops.sh check`<br>`./scripts/aws-ops.sh ps`<br>`./scripts/aws-ops.sh gh-secrets`<br>`./scripts/aws-ops.sh gh-deploy`<br>*(ou via `make aws-check`, `make aws-ps`, `make aws-secrets`, `make aws-deploy-all`, `make aws-workflows`)* |
| [`aws-bootstrap-tfstate.sh`](aws-bootstrap-tfstate.sh) | Cria o bucket S3 criptografado/versionado (`portal-b2b-terraform-state-<env>`) e a tabela DynamoDB (`portal-b2b-terraform-locks-<env>`) para ativar o backend remoto do Terraform (`INF-11`, `RES-10`). | `./scripts/aws-bootstrap-tfstate.sh integracao us-east-2` |
| [`aws-rto-exercise.sh`](aws-rto-exercise.sh) | Automatiza e cronometra em UTC o exercício de recuperação de desastres (`RNF-37` — RTO ≤ 60 min) em `hml` (`dry-run`, `rebuild-app`, `full-env`), bloqueando execução destrutiva em `prod` e gerando `docs/EVIDENCIA-EXERCICIO-RTO-<env>.md`. | `./scripts/aws-rto-exercise.sh --env hml --mode dry-run`<br>`./scripts/aws-rto-exercise.sh --env hml --mode rebuild-app --operator "Nome"` |
| [`aws-demo-tests.sh`](aws-demo-tests.sh) | Suíte de testes e provas de banca ao vivo na AWS (`borda`, `ratelimit`, `redpanda`, `seguranca`, `failover` e `all`): valida HTTP 301, HTTPS, balanceamento `app1`/`app2`, 9 APIs, 7 fronts, rate limit 429, payload 413, 30 tópicos + 9 DLTs RF=3 e failover zero-downtime. | `./scripts/aws-demo-tests.sh all`<br>*(ou `make aws-test-all`, `make aws-test-failover`)* |

---

## 2. Uso nas EC2 da AWS (ou chamados via SSM / GitHub Actions)

| Script | Onde roda | Para que serve | Exemplo de uso |
|---|---|---|---|
| [`aws-sync-env.sh`](aws-sync-env.sh) | `app1` e `app2` | Busca os 5 segredos no AWS Secrets Manager (`database`, `auth-jwt`, `redis`, `redpanda` e `usuarios-email`), preserva `COMPOSE_PROFILES` e gera `/opt/portal-b2b/.env` (runtime, sem `DB_ADMIN_*`), `/opt/portal-b2b/.env.usuarios` (chave RSA PEM multilinha, `JWT_KEY_ID`, `RESEND_API_KEY`, `PASSWORD_RESET_*` e `EMPRESA_EVENT_ENABLED` exclusivos do `usuarios-service`) e `/opt/portal-b2b/.env.admin` (admin segregado), todos `chmod 600`. | `sudo ./scripts/aws-sync-env.sh <RDS_HOST> <MSG_IP> <ECR_REGISTRY> us-east-2 integracao` |
| [`aws-init-rds.sh`](aws-init-rds.sh) | `app1` | Garante as roles `portal_ddl` e 9 `svc_*` no RDS PostgreSQL 17 com senhas do Secrets Manager, chama `aws-migrate-rds.sh` (repassando `--reset-database --confirm-destroy` se informado) e valida login TLS + `public.perfil`. | `./scripts/aws-init-rds.sh`<br>`./scripts/aws-init-rds.sh --reset-database --confirm-destroy` |
| [`aws-migrate-rds.sh`](aws-migrate-rds.sh) | `app1` (manual ou GitHub Actions do `BDSD`) | Adquire lock (`flock`), baixa o commit exato de [`zzMaverick/BDSD`](https://github.com/zzMaverick/BDSD), aplica baseline (`01_estrutura.sql` e `02_carga_perfis.sql`) + `migrations/*.sql` pendentes com controle `SHA-256` em `public.schema_migrations` e reaplica permissões das roles `svc_*` no schema `public`. | `./scripts/aws-migrate-rds.sh --ref main` |
| [`aws-deploy-service.sh`](aws-deploy-service.sh) | `app1` e `app2` (via GitHub Actions dos serviços) | Faz pull da imagem no ECR, atualiza a tag do serviço em `.env.tags`, recria apenas aquele container e aguarda validação de saúde (`/health/ready` ou `/health`). | `./scripts/aws-deploy-service.sh produtos-service <TAG>` |
| [`aws-setup-redpanda-cluster.sh`](aws-setup-redpanda-cluster.sh) | `msg`, `app1` e `app2` (como root/sudo) | Configura o cluster Redpanda de 3 nós (topologia 2+1: `rp-2` em `msg`, `rp-0` em `app1`, `rp-1` em `app2`) com certificados TLS + CA + `truststore.p12` e autenticação `SASL/SCRAM-SHA-256`. | `sudo ./scripts/aws-setup-redpanda-cluster.sh msg <MSG_IP> <APP1_IP> <APP2_IP> us-east-2 integracao` |
| [`aws-setup-observability.sh`](aws-setup-observability.sh) | `app1`, `app2` e `msg` (como root/sudo) | Configura CloudWatch Agent e timer de métricas em EC2 já existentes, sem interromper containers. | `sudo ./scripts/aws-setup-observability.sh app integracao us-east-2` |
| [`aws-publish-kafka-lag.sh`](aws-publish-kafka-lag.sh) | `msg` (`rp-2`, via systemd timer a cada 60s) | Coleta o `ConsumerLag` por consumer group e máximo agregado no Redpanda (com suporte automático a `SASL_SSL` ou `PLAINTEXT`) e publica no Amazon CloudWatch (`PortalB2B/<env>`). | Executado automaticamente por `portal-b2b-kafka-lag.timer` |
| [`aws-migrate-logistica.sh`](aws-migrate-logistica.sh) | `app1` *(legado)* | Script anterior específico para migrações dos schemas legados `logistica` e `transportadoras` do Grupo 5. Substituído pelo fluxo unificado de `aws-migrate-rds.sh` (`zzMaverick/BDSD`). | *(Mantido apenas como referência histórica)* |
