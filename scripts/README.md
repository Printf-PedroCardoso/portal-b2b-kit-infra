# Catálogo de Scripts — Infraestrutura Portal B2B

Índice rápido de todos os scripts da pasta `scripts/`, onde cada um deve ser executado e para que serve.

> **Dica rápida no terminal:** rode `make help` na raiz do repositório para ver todos os atalhos de 1 linha (locais e AWS), ou `./scripts/aws-ops.sh --help` para os comandos de operação AWS.

---

## 1. Uso na Sua Máquina Local

| Script | Para que serve | Exemplo de uso |
|---|---|---|
| [`aws-ops.sh`](aws-ops.sh) | CLI rápido de operação AWS: abre sessão SSM em `app1`/`app2`/`msg`, mostra status (EC2 + SSM + RDS), lista containers (`ps`), puxa logs (Docker e CloudWatch), roda comandos remotos e dispara migrations/reset do RDS. | `./scripts/aws-ops.sh status`<br>`./scripts/aws-ops.sh ssh app1`<br>`./scripts/aws-ops.sh logs app1 gateway 100`<br>*(ou via `make aws-app1`, `make aws-logs`, etc.)* |
| [`init_topics.sh`](init_topics.sh) | Cria/verifica os 26 tópicos oficiais no cluster Redpanda (local ou remoto via `KAFKA_BOOTSTRAP_SERVERS`). | `./scripts/init_topics.sh` *(ou `make init-topics`)* |

---

## 2. Uso nas EC2 da AWS (ou chamados via SSM / GitHub Actions)

| Script | Onde roda | Para que serve | Exemplo de uso |
|---|---|---|---|
| [`aws-sync-env.sh`](aws-sync-env.sh) | `app1` e `app2` | Busca segredos no AWS Secrets Manager (`database`, `auth-jwt`, `redis`) e gera `/opt/portal-b2b/.env` com permissão `600`. | `./scripts/aws-sync-env.sh <RDS_HOST> <MSG_IP> <ECR_REGISTRY>` |
| [`aws-init-rds.sh`](aws-init-rds.sh) | `app1` | Garante as roles `portal_ddl` e 9 `svc_*` com senhas do Secrets Manager, chama `aws-migrate-rds.sh` (repassando `--reset-database --confirm-destroy` se informado) e valida login TLS + `public.perfil`. | `./scripts/aws-init-rds.sh`<br>`./scripts/aws-init-rds.sh --reset-database --confirm-destroy` |
| [`aws-migrate-rds.sh`](aws-migrate-rds.sh) | `app1` (manual ou GitHub Actions do `BDSD`) | Baixa o commit exato do `zzMaverick/BDSD`, aplica baseline (`01_estrutura.sql` e `02_carga_perfis.sql`) + `migrations/*.sql` pendentes com controle em `public.schema_migrations` (`SHA-256`) e reaplica permissões das roles `svc_*`. | `./scripts/aws-migrate-rds.sh --ref main` |
| [`aws-deploy-service.sh`](aws-deploy-service.sh) | `app1` e `app2` (via GitHub Actions dos microsserviços) | Faz pull da imagem no ECR, atualiza a tag do serviço em `.env.tags` e recria apenas o container daquele microsserviço. | `./scripts/aws-deploy-service.sh produtos-service <TAG>` |
| [`aws-setup-observability.sh`](aws-setup-observability.sh) | `app1`, `app2` e `msg` (como root/sudo) | Configura CloudWatch Agent, ADOT Collector e timer de métricas em EC2 já existentes, sem interromper containers. | `sudo ./scripts/aws-setup-observability.sh app integracao us-east-2` |
| [`aws-publish-kafka-lag.sh`](aws-publish-kafka-lag.sh) | `msg` (`rp-2`, via systemd timer a cada 60s) | Coleta o `ConsumerLag` do Redpanda e publica métrica customizada no Amazon CloudWatch. | Executado automaticamente pelo systemd timer |
| [`aws-migrate-logistica.sh`](aws-migrate-logistica.sh) | `app1` *(legado)* | Script anterior específico para migrações dos schemas antigos `logistica` e `transportadoras` do Grupo 5. Substituído pelo fluxo unificado de `aws-migrate-rds.sh` (`zzMaverick/BDSD`). | *(Mantido apenas como referência histórica)* |
