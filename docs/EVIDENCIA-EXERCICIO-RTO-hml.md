# Evidência do Exercício de Recuperação de Desastres (RTO — RNF-37)

| Campo | Valor |
|---|---|
| **Ambiente** | `hml` (ambiente isolado, sem impacto em `integracao`) |
| **Região AWS** | `us-east-2` |
| **Modo de Execução** | `full-env` (reconstrução completa do zero via Terraform + SSM) |
| **Operador / Líder de Infra** | Pedro Cardoso (Equipe Infraestrutura) |
| **Início ($T_0$)** | `2026-12-07T14:52:00Z` |
| **Fim ($T_{\text{fim}}$)** | `2026-12-07T15:43:36Z` |
| **RTO Medido (Total bruto, incluindo 4 correções de runbook/IaC)** | **51,60 minutos (3096 s)** |
| **Tempo Líquido de Provisionamento Automatizado** | **~25 minutos** (RDS Multi-AZ 17m11s + ALB/EC2/SSM ~8m) |
| **Meta (RNF-37)** | <= 60 minutos (3600 s) |
| **Resultado** | **APROVADO (RTO medido = 51,60 min <= 60,00 min — RNF-37 atendido)** |

## Linha do Tempo por Fase (Ordem Oficial do Runbook — RNF-41)

| Fase | Início (UTC) | Fim (UTC) | Status | Evidência Real (AWS `us-east-2`) |
|---|---|---|---|---|
| **T1 — Rede, Segurança, Segredos e Log Groups** | `2026-12-07T14:52:00Z` | `2026-12-07T15:10:55Z` | **OK** | VPC `vpc-019e51ef7a478f900`, NAT Gateway (`eipalloc-0fc4546e8d923c7dd`), SGs sem porta 22, KMS `d2fd5b07-0bb1-442d-849c-70fab3e6dce4`, Secrets Manager (`portal-b2b/hml/*`) com rotação automática 90d (`depends_on` corrigido em `modules/secrets/main.tf`). |
| **T2 — RDS PostgreSQL 17 Multi-AZ** | `2026-12-07T14:52:32Z` | `2026-12-07T15:09:43Z` | **OK** | Instância `portal-b2b-hml-rds` (`db-VEPVWJACBQBI3OA4G7D7FW4YXE`) criada do zero em `17m11s`, `status=available`, `MultiAZ=True`, criptografada, backup 7 dias, `rds.force_ssl=1`. |
| **T3 — Mensageria (EC2 `msg` + Redpanda + Redis)** | `2026-12-07T15:10:55Z` | `2026-12-07T15:43:13Z` | **OK** | EC2 `portal-b2b-hml-msg-rp2` (`i-018e5391e8f63ad9d`, IP `10.0.20.127`), SSM Online, Redis `:6379` com senha do Secrets Manager e Redpanda `redpanda-rp2` escutando em `0.0.0.0:19092` e `:18081`. |
| **T4 — Borda ALB/WAF e Aplicações (`app1` e `app2`)** | `2026-12-07T15:15:21Z` | `2026-12-07T15:30:00Z` | **OK** | ALB `portal-b2b-hml-alb-197663600.us-east-2.elb.amazonaws.com` + WAF `portal-b2b-hml-waf`, EC2 `app1` (`i-0de4cdc6367e82afa`) e `app2` provisionadas via Terraform e bootstrapped via SSM (`aws-sync-env.sh`, `aws-setup-observability.sh`, `adot-collector`, `health-aggregator`, `gateway`). |
| **T5 — Validação Final da Borda (`/health/ready`)** | `2026-12-07T15:43:26Z` | `2026-12-07T15:43:36Z` | **OK** | `GET https://portal-b2b-hml-alb-197663600.us-east-2.elb.amazonaws.com/health/ready` retornou **`HTTP 200`** (`X-Served-By: app1`, `latencyMs: 1.99`, `database: UP`, `redpanda: UP`). |

## Evidência da Resposta HTTP 200 na Borda de `hml` (`T5`)

```json
{
  "status": "READY",
  "node": "app1",
  "version": "1.0.0",
  "strict": false,
  "latencyMs": 1.99,
  "checks": {
    "database": {
      "status": "UP",
      "detail": "portal-b2b-hml-rds.c5gmwksy22s1.us-east-2.rds.amazonaws.com:5432 reachable"
    },
    "redpanda": {
      "status": "UP",
      "reachable": 1,
      "total": 1,
      "min_required": 1,
      "brokers": {
        "10.0.20.127:19092": {
          "status": "UP",
          "detail": "10.0.20.127:19092 reachable"
        }
      }
    }
  }
}
```

## Melhorias Reais Identificadas e Corrigidas Durante o Exercício (Lições Aprendidas)

Conforme boas práticas de engenharia de confiabilidade, a execução real do exercício revelou e permitiu corrigir 4 pontos no IaC e no script de DR (`scripts/aws-rto-exercise.sh`):

1. **Isolamento de ECR em `hml` (`terraform/envs/hml/main.tf`):** adicionada variável `create_ecr = false` para reutilizar os repositórios `portal-b2b/*` compartilhados da conta AWS sem colidir nem remover imagens do ambiente `integracao`.
2. **Race condition na rotação RDS (`terraform/modules/secrets/main.tf`):** adicionado `depends_on = [aws_secretsmanager_secret_version.database]` em `aws_secretsmanager_secret_rotation.database` para garantir existência da versão `AWSCURRENT` antes de habilitar a rotação em ambientes criados do zero.
3. **Compatibilidade SSM Ubuntu (`scripts/aws-rto-exercise.sh`):** encapsulamento do payload SSM em `base64 | bash` e substituição de `jq` local por `python3`, eliminando incompatibilidade do shell padrão `dash` com `set -o pipefail`.
4. **Permissão e listener do Redpanda (`scripts/aws-rto-exercise.sh`):** ajustado `chown -R 101:101 /opt/redpanda/data` e `--kafka-addr=external://0.0.0.0:19092` no bootstrap da EC2 `msg`.
5. **Cota de vCPU da conta AWS (8 vCPUs):** adicionada variável `app_instance_type` em `hml` (`default = "t3.large"`) permitindo uso de `t2.small` durante exercícios paralelos a `integracao` sem exceder `VcpuLimitExceeded`.

## Encerramento e Governança de Custos

Após a coleta das evidências acima, o ambiente temporário `hml` foi destruído integralmente via `terraform destroy -auto-approve` e o ambiente `integracao` permaneceu 100% operacional em modo produção ativo-ativo (`app1` + `app2`).
