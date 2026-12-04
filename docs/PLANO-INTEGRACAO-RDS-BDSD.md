# Plano de Implementação — Autonomia da Equipe de Banco de Dados no RDS (`zzMaverick/BDSD`)

> [!NOTE]
> **Status: CONCLUÍDO (Registro Histórico — implementado no commit `6e89f75`).**  
> O upgrade do RDS para **PostgreSQL 17**, os scripts `scripts/aws-migrate-rds.sh` e `scripts/aws-init-rds.sh`, o template `docs/templates/deploy-banco-bdsd.yml` e a sincronização em `.github/workflows/deploy-infra.yml` **já estão em vigor**.  
> - **Ajuste de implementação:** o controle de concorrência em `scripts/aws-migrate-rds.sh` utiliza lock local via `flock` (`/tmp/portal-b2b-rds-migrate.lock`) na `app1` em vez de `pg_advisory_lock`.  
> - Para operar o fluxo atual no dia a dia, consulte o guia oficial [**`docs/GUIA-DEPLOY-BANCO.md`**](GUIA-DEPLOY-BANCO.md).

## 1. Objetivo
Transferir 100% do controle de schema, criação de tabelas e evoluções do banco de dados (`portal_b2b`) no **Amazon RDS** para a equipe de Banco de Dados (repositório [`zzMaverick/BDSD`](https://github.com/zzMaverick/BDSD)), de forma que:
1. O RDS utilize oficialmente o SQL definido pela equipe no repositório `BDSD`.
2. Todo commit/merge na branch `main` do `zzMaverick/BDSD` contendo novas migrations seja validado e aplicado **automaticamente** no RDS, sem intervenção manual da equipe de Infraestrutura.
3. Os microsserviços continuem recebendo automaticamente as permissões (`GRANT`) sobre novas tabelas/sequences criadas pela equipe de BD.
4. A segurança da infraestrutura seja preservada (RDS permanece privado na VPC e credenciais do banco continuam no AWS Secrets Manager).

---

## 2. Diagnóstico do Estado Atual (Pontos de Atenção)

Durante a análise da infraestrutura atual e do repositório `zzMaverick/BDSD`, foram identificados 4 pontos críticos que o plano precisa endereçar:

1. **RDS privado (sem acesso direto do GitHub Actions):**
   * O RDS está em subnet privada (`publicly_accessible = false`).
   * **Solução:** Seguir o padrão já adotado em `docs/templates/deploy-microservico.yml`, disparando a execução via **AWS SSM (`aws ssm send-command`)** exclusivamente na instância **`app1`** (`Ambiente=integracao`, `Role=Application`, `Node=app1`), evitando execuções concorrentes em `app1` e `app2`.

2. **Scripts atuais do `BDSD` não são idempotentes:**
   * `00_criar_banco.sql` (`CREATE DATABASE portal_b2b;`) **não deve** rodar no RDS (o banco já é criado pelo Terraform).
   * `01_estrutura.sql` e `02_carga_perfis.sql` são scripts de instalação única; reexecutá-los em um banco já criado gera erro.
   * `03_dados_demonstracao.sql`, `04_consultas_validacao.sql` e `05_testes_aceitacao.sql` são exclusivos para testes isolados e **não devem** rodar no RDS de integração.
   * **Solução:** Adotar uma tabela de controle de versão (`public.schema_migrations`) + pasta `migrations/` no repositório `BDSD` para evoluções incrementais.

3. **Script `scripts/aws-init-rds.sh` desatualizado após o último commit:**
   * Atualmente ainda referencia `database/01-init.sql` (que foi renomeado para `database/01-init.legacy.sql`).
   * **Solução:** Atualizar o `scripts/aws-init-rds.sh` para cuidar apenas do bootstrap de roles/senhas/permissões (e delegar o schema ao novo script de migration conectado ao `BDSD`).

4. **Versão do PostgreSQL (RDS 16 → Upgrade para 17):**
   * O `terraform/modules/rds/main.tf` atualmente provisiona **PostgreSQL 16**, enquanto o `BDSD` e o `docker-compose.yml` local usam **PostgreSQL 17.6**.
   * **Solução:** Atualizar o módulo Terraform do RDS para **PostgreSQL 17** (`engine_version = "17"`, `allow_major_version_upgrade = true` e parameter group `postgres17` com `create_before_destroy = true`), garantindo 100% de paridade entre local, CI (`postgres:17.6-alpine`) e AWS RDS.

---

## 3. Arquitetura da Solução

```text
[Equipe de BD] -- git push main --> [GitHub: zzMaverick/BDSD]
                                            |
                                    (GitHub Actions)
                                            |
                    +-----------------------+-----------------------+
                    |                                               |
       1. Job: Validar SQL (CI)                        2. Job: Deploy RDS (CD)
       Sobe Postgres temporário no                     Chama AWS SSM SendCommand
       runner e testa 01_estrutura,                    apenas na EC2 app1:
       02_carga_perfis e migrations/*                  /opt/portal-b2b/scripts/aws-migrate-rds.sh
                                                                    |
                                                                    v
                                                       [EC2 app1 (VPC Privada)]
                                                       - Adquire pg_advisory_lock
                                                       - Baixa SQL do commit exato do BDSD
                                                       - Aplica baseline (se 1ª vez)
                                                       - Aplica migrations/*.sql pendentes
                                                       - Registra em public.schema_migrations
                                                       - Reaplica GRANTs das roles svc_*
                                                                    |
                                                                    v
                                                          [Amazon RDS (portal_b2b)]
```

---

## 4. Contrato de Organização no Repositório `zzMaverick/BDSD`

Para que a automação funcione sem quebrar o banco de produção/integração:

* **Baseline (mantidos intactos, executados uma única vez na criação):**
  * `01_estrutura.sql`
  * `02_carga_perfis.sql`
* **Evoluções futuras (pasta nova `migrations/`):**
  * Qualquer alteração de tabela, coluna, índice, constraint ou carga obrigatória deve ser criada como um **novo arquivo SQL imutável** dentro de `migrations/`, com numeração sequencial:
    * Ex.: `migrations/001_add_coluna_exemplo.sql`
    * Ex.: `migrations/002_create_tabela_auditoria.sql`
  * **Regra de ouro:** nunca editar uma migration já aplicada na `main`; sempre criar uma nova com o próximo número.
  * Arquivos `00_criar_banco.sql`, `03_dados_demonstracao.sql`, `04_consultas_validacao.sql` e `05_testes_aceitacao.sql` **nunca** são aplicados no RDS.

---

## 5. Etapas de Implementação

### Etapa 0 — Upgrade do RDS para PostgreSQL 17 no Terraform
* Atualizar `terraform/modules/rds/main.tf`:
  * Alterar `aws_db_parameter_group.this`:
    * `name = "${var.project_name}-${var.environment}-pg17-params"`
    * `family = "postgres17"`
    * Adicionar `lifecycle { create_before_destroy = true }` (obrigatório na AWS para permitir que o RDS troque de parameter group antes do Terraform destruir o antigo `pg16-params`).
  * Alterar `aws_db_instance.this`:
    * `engine_version = "17"`
    * `allow_major_version_upgrade = true`

### Etapa 1 — Script Runner de Migrations no `kit-integracao-infraestrutura`
* Criar `scripts/aws-migrate-rds.sh` (executado na EC2 `app1`):
  * Lê configurações de `/opt/portal-b2b/.env` e credenciais de `portal_admin` / `portal_ddl` do AWS Secrets Manager (com `PGSSLMODE=require`).
  * Aceita parâmetros: `--ref <commit_sha_ou_branch>` (padrão `main`), `--repo <owner/repo>` (padrão `zzMaverick/BDSD`) e `--reset-database --confirm-destroy` (uso **exclusivamente manual** pela Infra na transição inicial; **nunca** exposto no GitHub Actions).
  * **Modo Reset Total (`--reset-database --confirm-destroy`):**
    1. Conecta no banco administrativo `postgres` como `portal_admin`.
    2. Encerra conexões ativas no `portal_b2b` (`pg_terminate_backend`).
    3. Executa `DROP DATABASE IF EXISTS portal_b2b;` e `CREATE DATABASE portal_b2b;` — removendo completamente todos os schemas legados (`usuarios`, `produtos`, `fornecimentos`, `demanda`, `mercado`, `negociacao`, `pedidos`, `logistica`, `transportadoras`), tabelas antigas e dados anteriores, sem precisar destruir/recriar a instância RDS no Terraform.
    4. Em seguida, segue normalmente para aplicar o baseline do `zzMaverick/BDSD` e reaplicar as permissões das roles `svc_*`.
  * Usa `pg_advisory_lock` para garantir que apenas uma migration execute por vez.
  * Cria a tabela de controle `public.schema_migrations` caso não exista:
    ```sql
    CREATE TABLE IF NOT EXISTS public.schema_migrations (
        version     TEXT PRIMARY KEY,
        checksum    TEXT NOT NULL,
        git_ref     TEXT NOT NULL,
        applied_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
    );
    ```
  * **Fluxo de execução:**
    1. Clona/baixa os arquivos do commit exato (`--ref`) de `https://github.com/zzMaverick/BDSD`.
    2. Verifica se o baseline (`01_estrutura.sql` e `02_carga_perfis.sql`) já está registrado em `public.schema_migrations`:
       * Se o banco estiver vazio, executa `01_estrutura.sql` e `02_carga_perfis.sql` com `psql -v ON_ERROR_STOP=1` e registra ambos.
       * Se já estiver aplicado, pula o baseline.
    3. Lista todos os arquivos `migrations/*.sql` em ordem lexicográfica (`sort`).
    4. Para cada arquivo ainda não presente em `public.schema_migrations`:
       * Executa dentro de transação (`psql -v ON_ERROR_STOP=1 --single-transaction`).
       * Calcula o `sha256sum` e insere o registro em `public.schema_migrations`.
    5. Para arquivos já aplicados, valida o checksum (alerta/falha caso alguém tenha alterado uma migration antiga).
    6. Ao final, reaplica `database/permissions/01_roles_e_permissoes.sql` para garantir que todas as roles `svc_*` tenham `SELECT, INSERT, UPDATE, DELETE` em quaisquer novas tabelas e `USAGE, SELECT` em novas sequences.

### Etapa 2 — Atualizar `scripts/aws-init-rds.sh`
* Corrigir a referência quebrada a `database/01-init.sql` (que virou `01-init.legacy.sql`).
* Fazer o `aws-init-rds.sh` focar exclusivamente em:
  1. Garantir a criação das roles (`portal_ddl` e as 9 roles `svc_*`) e sincronizar suas senhas com o AWS Secrets Manager.
  2. Chamar `/opt/portal-b2b/scripts/aws-migrate-rds.sh` para aplicar o baseline e migrations do `zzMaverick/BDSD`.
  3. Validar a conexão TLS das roles de aplicação.

### Etapa 3 — Template de Workflow GitHub Actions para a Equipe de BD
* Criar `docs/templates/deploy-banco-bdsd.yml` (que a equipe de BD copiará para `.github/workflows/deploy-rds.yml` no repo `zzMaverick/BDSD`):
  * **Triggers:** `push` na branch `main` (paths: `01_estrutura.sql`, `02_carga_perfis.sql`, `migrations/**`) e `workflow_dispatch`.
  * **Concorrência:** `concurrency: { group: deploy-rds-integracao, cancel-in-progress: false }` (enfileira execuções sem cancelar migration em andamento).
  * **Job 1 (`validate-sql`):** sobe um serviço `postgres:17.6-alpine` no próprio GitHub Actions, executa `01_estrutura.sql`, `02_carga_perfis.sql` e todas as `migrations/*.sql` em ordem. Se houver qualquer erro de sintaxe ou FK, bloqueia o deploy antes de tocar no RDS.
  * **Job 2 (`apply-rds`):** depende do Job 1 (`needs: validate-sql`), autentica na AWS usando os mesmos secrets `AWS_ACCESS_KEY_ID` e `AWS_SECRET_ACCESS_KEY` já utilizados pelos outros grupos, dispara via SSM na instância **`app1`** (`Key=tag:Node,Values=app1`):
    ```bash
    /opt/portal-b2b/scripts/aws-migrate-rds.sh --ref "${GITHUB_SHA}"
    ```
    e exibe o stdout/stderr completo na aba Actions do GitHub.

### Etapa 4 — Atualizar Workflow de Infraestrutura e Documentação
* Verificar `.github/workflows/deploy-infra.yml` para garantir que atualizações em `scripts/aws-*.sh` e `database/permissions/**` sejam sincronizadas automaticamente em `app1` e `app2` (adicionar `"database/permissions/**"` nos `paths`).
* Criar um guia curto `docs/GUIA-DEPLOY-BANCO.md` explicando o fluxo de migrations para a equipe de BD (semelhante a `docs/GUIA-DEPLOY-GRUPOS.md`).

### Etapa 5 — Upgrade para PG 17, Reset Total e Transição Inicial do RDS (Ação Controlada da Infra)
* Para subir o RDS para PostgreSQL 17, desmontar tudo o que existe hoje (incluindo os 9 schemas legados criados pelo `01-init.legacy.sql` e migrações antigas) e começar 100% do zero com o repositório `zzMaverick/BDSD`, será documentado o passo a passo exato:
  1. *(Opcional)* Tirar um snapshot manual do RDS na AWS antes do upgrade/reset, caso queira histórico.
  2. Aplicar o Terraform em `terraform/envs/integracao` (`terraform plan` e `terraform apply`) para realizar o major version upgrade do RDS de PostgreSQL 16 para **PostgreSQL 17** (leva ~5–15 min com reinício do RDS).
  3. Sincronizar os novos scripts na `app1` (`git pull` ou workflow `Sync Infra e Gateway`).
  4. Executar na `app1` o reset total + inicialização a partir do `zzMaverick/BDSD`:
     ```bash
     /opt/portal-b2b/scripts/aws-init-rds.sh --reset-database --confirm-destroy
     ```
     Isso recria o banco `portal_b2b` zerado (mantendo a instância RDS 17, rede, Secrets Manager e roles), aplica `01_estrutura.sql` e `02_carga_perfis.sql` direto do `zzMaverick/BDSD`, registra o baseline em `public.schema_migrations` e aplica as permissões das 9 roles `svc_*` no schema `public`.
  5. Configurar os secrets `AWS_ACCESS_KEY_ID` e `AWS_SECRET_ACCESS_KEY` (os mesmos usados pelos demais grupos) no repositório `zzMaverick/BDSD`.

---

## 6. Entregáveis Obrigatórios Após a Execução deste Plano

Quando este plano for aprovado e executado, a resposta final deverá incluir obrigatoriamente:
1. **Resumo das alterações realizadas** (arquivos criados/modificados no `kit-integracao-infraestrutura`).
2. **Passo a passo manual para a equipe de Infraestrutura** (o que precisa ser rodado na AWS / GitHub: sync na `app1`, criação de secrets no repo `BDSD`, inicialização do RDS e validação).
3. **Mensagem padrão pronta para WhatsApp** destinada à equipe de Banco de Dados, explicando de forma direta e amigável:
   * Que eles agora têm autonomia total sobre o RDS via GitHub Actions.
   * Quais arquivos/pastas eles precisam adicionar no repositório `zzMaverick/BDSD` (`.github/workflows/deploy-rds.yml` e pasta `migrations/`).
   * As regras de boas práticas (nunca editar migration aplicada, sempre criar novo arquivo numerado, não colocar dados de teste em `migrations/`).
   * Como acompanhar os logs de execução na aba Actions.

---

## 7. Decisões Confirmadas (Pronto para Execução)

1. **Banco RDS atual:** Desmontar tudo no banco `portal_b2b` (reset total com `DROP/CREATE DATABASE`) e começar do zero com o SQL do `zzMaverick/BDSD`.
2. **Versão do PostgreSQL no RDS:** Incluir upgrade do Terraform (`terraform/modules/rds/main.tf`) para **PostgreSQL 17** (`postgres17` parameter group + `allow_major_version_upgrade = true`) e CI com `postgres:17.6-alpine`.
3. **Credenciais AWS para o repo `zzMaverick/BDSD`:** Utilizar os mesmos secrets `AWS_ACCESS_KEY_ID` e `AWS_SECRET_ACCESS_KEY` já usados pelos demais grupos no GitHub Actions.
