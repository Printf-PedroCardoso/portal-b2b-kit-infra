# Guia de Acesso ao Amazon RDS — Equipe de Banco de Dados

Este guia é voltado diretamente para a **Equipe de Banco de Dados** e explica tudo o que vocês têm liberado no **Amazon RDS (PostgreSQL 17)** do ambiente de integração, como configurar a máquina local e como conectar usando **DBeaver, pgAdmin, DataGrip, `psql`, `pg_dump`/`pg_restore`** e **AWS CLI**.

---

## 1. O que vocês têm liberado

Vocês possuem um usuário IAM dedicado (`portal-b2b-integracao-dba`) com acesso via **AWS CLI + Túnel SSM** (sem necessidade de acesso ao navegador/Console da AWS). Com ele, vocês conseguem:

- **Conectar direto no PostgreSQL 17 do RDS** usando qualquer cliente SQL (DBeaver, pgAdmin, DataGrip, `psql`, `pg_dump`, `pg_restore`);
- **Usar o usuário master `portal_admin`** dentro do banco (`rds_superuser`, nível máximo permitido pela AWS no RDS: criar/alterar schemas, tabelas, índices, roles, `GRANT`/`REVOKE`, backups e restaurações);
- **Consultar todas as credenciais do banco** no AWS Secrets Manager (`portal-b2b/integracao/database`: endpoint, `portal_admin`, `portal_ddl` e as 9 roles `svc_*`);
- **Operar o RDS via AWS CLI:** consultar status/configurações, criar/copiar/deletar snapshots manuais, testar restore de snapshot e Point-in-Time Recovery (PITR), reiniciar instância / testar failover Multi-AZ e gerenciar Parameter Groups;
- **Ler logs e métricas do PostgreSQL** no Amazon CloudWatch (`/aws/rds/instance/portal-b2b-integracao-rds/postgresql`).

> **Por que a conexão usa túnel SSM e não IP direto?**  
> Pelos requisitos de segurança do projeto (`INF-02`, `INF-06`, `CA-08`), o RDS fica em sub-rede privada sem IP público e com TLS obrigatório (`rds.force_ssl = 1`). O túnel SSM cria uma ponte segura da sua máquina até a porta `5432` do RDS sem expor o banco na internet.
>
> **Proteções ativas:** a exclusão (`DeleteDBInstance`) da instância principal `portal-b2b-integracao-rds` é bloqueada na política IAM para evitar acidentes.

---

## 2. Configuração inicial na sua máquina (fazer 1 vez)

### 2.1 Instalar os 2 pré-requisitos
1. **AWS CLI v2:** <https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html>
2. **Session Manager Plugin:** <https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html>

Para confirmar que os dois estão instalados, abra um terminal novo e rode:
```bash
aws --version
session-manager-plugin --version
```

### 2.2 Configurar as credenciais recebidas da Infra
Rode `aws configure` e preencha com as chaves enviadas pela equipe de Infraestrutura:

```bash
aws configure
```
- **AWS Access Key ID:** *(chave recebida da Infra)*
- **AWS Secret Access Key:** *(chave secreta recebida da Infra)*
- **Default region name:** `us-east-2`
- **Default output format:** `json`

*(Se você já usa outra conta AWS na sua máquina, use um perfil separado com `aws configure --profile bdsd` e passe `--profile bdsd` nos comandos abaixo.)*

---

## 3. Como pegar o endpoint e as senhas do banco

As credenciais do PostgreSQL (`portal_admin`, `portal_ddl` e as 9 roles `svc_*`) ficam sempre atualizadas no AWS Secrets Manager:

**Linux / macOS / Windows PowerShell:**
```bash
aws secretsmanager get-secret-value \
  --region us-east-2 \
  --secret-id portal-b2b/integracao/database \
  --query SecretString \
  --output text
```

*(Quem tiver este repositório clonado também pode rodar apenas `./scripts/aws-ops.sh rds-creds`.)*

No JSON retornado:
- `host`: endereço do RDS
- `dbname`: `portal_b2b`
- `username` / `password`: credencial `portal_admin` (`rds_superuser`) — **sempre use `password`**, pois a Lambda de rotação automática de 90 dias (`RNF-25`) atualiza o campo `password` (e não o campo legado `admin_password`)
- `ddl_user` / `ddl_password`: credencial `portal_ddl` (migrations)
- `roles`: senhas das 9 roles de microsserviços (`svc_*`)

---

## 4. Como conectar no PostgreSQL (DBeaver, pgAdmin, `psql`, `pg_dump`)

A conexão sempre segue 2 passos: **abrir o túnel em um terminal** e **conectar o cliente SQL em `127.0.0.1`**.

> **Atenção à porta local:** se você já tem um PostgreSQL local rodando na porta `5432`, troque `localPortNumber` para outra porta livre (ex.: `15432`) e use essa mesma porta no DBeaver/pgAdmin/`psql`.

### Passo 1 — Abrir o túnel SSM (mantenha esse terminal aberto)

**Opção A — Se você clonou este repositório (Linux / macOS / WSL):**
```bash
./scripts/aws-ops.sh rds-tunnel 5432
```

**Opção B — Linux / macOS sem precisar clonar o repositório:**
```bash
APP_ID=$(aws ec2 describe-instances --region us-east-2 \
  --filters "Name=tag:Ambiente,Values=integracao" "Name=tag:Role,Values=Application" "Name=instance-state-name,Values=running" \
  --query "Reservations[0].Instances[0].InstanceId" --output text)

RDS_HOST=$(aws rds describe-db-instances --region us-east-2 \
  --db-instance-identifier portal-b2b-integracao-rds \
  --query "DBInstances[0].Endpoint.Address" --output text)

aws ssm start-session \
  --region us-east-2 \
  --target "$APP_ID" \
  --document-name AWS-StartPortForwardingSessionToRemoteHost \
  --parameters "{\"host\":[\"$RDS_HOST\"],\"portNumber\":[\"5432\"],\"localPortNumber\":[\"5432\"]}"
```

**Opção C — Windows PowerShell (sem precisar clonar o repositório):**
```powershell
$APP_ID = aws ec2 describe-instances --region us-east-2 `
  --filters "Name=tag:Ambiente,Values=integracao" "Name=tag:Role,Values=Application" "Name=instance-state-name,Values=running" `
  --query "Reservations[0].Instances[0].InstanceId" --output text

$RDS_HOST = aws rds describe-db-instances --region us-east-2 `
  --db-instance-identifier portal-b2b-integracao-rds `
  --query "DBInstances[0].Endpoint.Address" --output text

aws ssm start-session `
  --region us-east-2 `
  --target $APP_ID `
  --document-name AWS-StartPortForwardingSessionToRemoteHost `
  --parameters "{`"host`":[`"$RDS_HOST`"],`"portNumber`":[`"5432`"],`"localPortNumber`":[`"5432`"]}"
```

Quando aparecer `Waiting for connections...`, o túnel está ativo.

---

### Passo 2 — Conectar no cliente SQL

#### DBeaver / pgAdmin / DataGrip
Configure uma nova conexão PostgreSQL com:

| Campo | Valor |
|---|---|
| **Host** | `127.0.0.1` (ou `localhost`) |
| **Port** | `5432` *(ou `15432`, se você abriu o túnel nessa porta)* |
| **Database** | `portal_b2b` |
| **Username** | `portal_admin` |
| **Password** | valor de `password` (fallback `admin_password`) obtido na Seção 3 |
| **SSL Mode** | **`require`** *(obrigatório — sem SSL o RDS recusa a conexão)* |

- **No DBeaver:** aba **SSL** → marque **Use SSL** → **SSL mode: `require`**.
- **No pgAdmin:** aba **Parameters** → **SSL mode: `Require`**.

#### Linha de comando (`psql`, `pg_dump` e `pg_restore`)
```bash
# Abrir prompt SQL interativo
PGSSLMODE=require psql -h 127.0.0.1 -p 5432 -U portal_admin -d portal_b2b

# Fazer backup lógico (ex.: validação RNF-40 / CA-06)
PGSSLMODE=require pg_dump -h 127.0.0.1 -p 5432 -U portal_admin -Fc -d portal_b2b -f portal_b2b.dump

# Restaurar em um banco de teste
PGSSLMODE=require pg_restore -h 127.0.0.1 -p 5432 -U portal_admin -d banco_teste portal_b2b.dump
```

*(No Windows PowerShell, defina `$env:PGSSLMODE="require"` antes de rodar `psql`/`pg_dump`.)*

---

## 5. Operações administrativas no RDS e Logs (AWS CLI)

Além da conexão SQL, vocês podem operar o RDS e consultar logs direto pelo terminal:

### Ver status, versão e endpoint do RDS
```bash
aws rds describe-db-instances \
  --region us-east-2 \
  --db-instance-identifier portal-b2b-integracao-rds \
  --query "DBInstances[0].{ID:DBInstanceIdentifier,Status:DBInstanceStatus,Version:EngineVersion,Class:DBInstanceClass,MultiAZ:MultiAZ,Endpoint:Endpoint.Address}" \
  --output table
```

### Ver logs do PostgreSQL no CloudWatch (`RNF-34`)
```bash
aws logs tail /aws/rds/instance/portal-b2b-integracao-rds/postgresql \
  --region us-east-2 \
  --since 30m \
  --format short
```
*(Adicione `--follow` para acompanhar os logs em tempo real.)*

### Criar snapshot manual (`RNF-39`, `CA-06`)
```bash
aws rds create-db-snapshot \
  --region us-east-2 \
  --db-instance-identifier portal-b2b-integracao-rds \
  --db-snapshot-identifier portal-b2b-integracao-snap-manual
```

### Listar snapshots disponíveis (automáticos e manuais)
```bash
aws rds describe-db-snapshots \
  --region us-east-2 \
  --db-instance-identifier portal-b2b-integracao-rds \
  --query "DBSnapshots[].{ID:DBSnapshotIdentifier,Tipo:SnapshotType,Status:Status,CriadoEm:SnapshotCreateTime}" \
  --output table
```

### Testar Point-in-Time Recovery / Restore (`RNF-38`, `CA-06`)
Sempre use um nome começando com **`portal-b2b-integracao-`** e passe explicitamente o Security Group do RDS (`--vpc-security-group-ids`) para que o túnel SSM via `app1`/`app2` consiga conectar na porta `5432`:
```bash
RDS_SG_ID=$(aws rds describe-db-instances --region us-east-2 \
  --db-instance-identifier portal-b2b-integracao-rds \
  --query "DBInstances[0].VpcSecurityGroups[0].VpcSecurityGroupId" --output text)

aws rds restore-db-instance-to-point-in-time \
  --region us-east-2 \
  --source-db-instance-identifier portal-b2b-integracao-rds \
  --target-db-instance-identifier portal-b2b-integracao-restore-teste \
  --use-latest-restorable-time \
  --db-subnet-group-name portal-b2b-integracao-dbsubnet-group \
  --vpc-security-group-ids "$RDS_SG_ID" \
  --no-publicly-accessible
```
Para conectar na instância restaurada, basta apontar o túnel SSM para o endpoint de `portal-b2b-integracao-restore-teste`.  
**Assim que finalizar o teste, apague a instância temporária** para não consumir créditos da conta:
```bash
aws rds delete-db-instance \
  --region us-east-2 \
  --db-instance-identifier portal-b2b-integracao-restore-teste \
  --skip-final-snapshot
```

### Reiniciar / testar failover Multi-AZ (`CA-14`)
```bash
# Reinício simples
aws rds reboot-db-instance \
  --region us-east-2 \
  --db-instance-identifier portal-b2b-integracao-rds

# Reinício forçando failover Multi-AZ (ativo em integracao)
aws rds reboot-db-instance \
  --region us-east-2 \
  --db-instance-identifier portal-b2b-integracao-rds \
  --force-failover
```

---

## 6. Combinados importantes

1. **Horário de funcionamento do ambiente:** a infraestrutura de integração desliga automaticamente às **00:00 (BRT)** e religa pela manhã (**09:50 BRT** para RDS + `msg` e **09:58 BRT** para `app1` e `app2`) para economizar créditos. Para abrir o túnel SSM, `app1`/`app2` e o RDS precisam estar ligados (janela ativa **09:58–00:00 BRT**).
2. **Evoluções definitivas de schema continuam via Git (`zzMaverick/BDSD`):** use o acesso direto para inspeção, debug, tuning, backups e testes de restauração; toda alteração definitiva de tabelas/colunas/índices deve ser commitada em `migrations/` conforme o [`GUIA-DEPLOY-BANCO.md`](GUIA-DEPLOY-BANCO.md).
3. **Não altere a senha do `portal_admin` via `ALTER USER`:** os scripts de deploy/migrations e a rotação automática leem a senha do AWS Secrets Manager.
4. **Instâncias temporárias de restore:** sempre comece o nome com `portal-b2b-integracao-` e **delete logo após validar** para preservar o orçamento mensal da conta.
5. **Problemas comuns na conexão:**
   - *Erro `no pg_hba.conf entry ... no encryption`:* faltou ativar **`SSL Mode = require`** no cliente SQL.
   - *Erro `Port 5432 is already in use`:* já existe PostgreSQL local rodando na `5432`; abra o túnel em outra porta (ex.: `15432`).
   - *`APP_ID` vazio ou `TargetNotConnected`:* as EC2 `app1`/`app2` estão paradas (fora do horário 09:58–00:00 BRT) — avise a equipe de Infra se precisar ligar fora do horário.
