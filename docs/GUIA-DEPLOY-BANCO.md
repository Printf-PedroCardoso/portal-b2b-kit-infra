# Guia de Deploy Automático de Banco de Dados — Equipe de BD (`zzMaverick/BDSD`)

Este guia explica como a equipe de Banco de Dados gerencia e aplica alterações de schema no **Amazon RDS (PostgreSQL 17)** de forma 100% autônoma via **GitHub Actions**, sem precisar acessar a AWS nem depender de ação manual da Equipe de Infraestrutura.

---

## 1. Como Funciona o Fluxo

1. **Baseline (executado uma única vez):**
   * `01_estrutura.sql` e `02_carga_perfis.sql` compõem a instalação inicial do banco `portal_b2b` e ficam registrados na tabela `public.schema_migrations`.
2. **Mudanças futuras (migrations incrementais):**
   * Toda nova alteração (criar tabela, adicionar coluna, criar índice, alterar constraint, inserir carga obrigatória) deve ser adicionada como um **novo arquivo `.sql` numerado** dentro da pasta `migrations/`:
     ```text
     migrations/
       001_add_indice_pedido_status.sql
       002_alter_empresa_add_campo.sql
     ```
3. **Validação automática (CI) + Aplicação no RDS (CD):**
   * Ao abrir **Pull Request** ou dar **`git push` na `main`** alterando `01_estrutura.sql`, `02_carga_perfis.sql` ou `migrations/**`, o GitHub Actions primeiro testa todos os scripts do zero em um container `postgres:17.6-alpine`.
   * Se a validação passar e o evento for `push` na `main` (ou execução manual), o workflow aplica automaticamente apenas as migrations novas no Amazon RDS e reaplica as permissões (`GRANT`) para os 9 microsserviços (`svc_*`), preservando as permissões por coluna das tabelas com Row-Level Security (`RLS`).

---

## 2. Regras Obrigatórias

1. **Nunca edite uma migration já aplicada na `main`:** o runner verifica o `SHA-256` de cada arquivo registrado em `public.schema_migrations` e bloqueia o deploy se um arquivo antigo for modificado. Para corrigir ou ajustar algo, crie um novo arquivo numerado (ex.: `003_fix_...sql`).
2. **Não altere `01_estrutura.sql` nem `02_carga_perfis.sql` esperando que rode no RDS já criado:** ambos são executados apenas uma vez no baseline. Qualquer evolução no RDS existente deve entrar em `migrations/`.
3. **Nunca coloque dados de teste/demonstração em `migrations/`:** arquivos como `00_criar_banco.sql`, `03_dados_demonstracao.sql`, `04_consultas_validacao.sql` e `05_testes_aceitacao.sql` são ignorados pela automação.
4. **Use transações e SQL válido para PostgreSQL 17:** se o arquivo não declarar `BEGIN; ... COMMIT;`, o runner o executa automaticamente dentro de uma transação única (`--single-transaction`) com `ON_ERROR_STOP=1`.

---

## 3. Como Ativar no Repositório `zzMaverick/BDSD`

1. Copie o arquivo modelo [`docs/templates/deploy-banco-bdsd.yml`](templates/deploy-banco-bdsd.yml) para **`.github/workflows/deploy-rds.yml`** no repositório `zzMaverick/BDSD`.
2. Crie a pasta **`migrations/`** (pode começar com um `.gitkeep` ou já com a primeira migration `001_...sql`).
3. Confirme com a Equipe de Infraestrutura que os Secrets **`AWS_ACCESS_KEY_ID`** e **`AWS_SECRET_ACCESS_KEY`** já estão cadastrados em *Settings → Secrets and variables → Actions* do repositório `zzMaverick/BDSD`.
4. Faça `git push` para a `main` (ou execute manualmente em **Actions → Deploy Banco de Dados (AWS RDS Integracao) → Run workflow**).

---

## 4. Acompanhamento e Logs

* Na aba **Actions** do repositório `zzMaverick/BDSD`:
  * O job **Validar SQL em PostgreSQL 17.6 (CI)** mostra imediatamente qualquer erro de sintaxe, constraint ou FK antes de tocar no RDS.
  * O job **Aplicar Migrations no Amazon RDS (via SSM em app1)** exibe o log completo de quais migrations foram aplicadas/puladas e a tabela final `public.schema_migrations`.
