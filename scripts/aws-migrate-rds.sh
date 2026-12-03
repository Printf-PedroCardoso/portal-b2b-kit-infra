#!/usr/bin/env bash
# ==============================================================================
# Runner oficial de migrations do RDS a partir do repositorio da equipe de BD
# (padrao: https://github.com/zzMaverick/BDSD).
#
# Executado na EC2 app1 (manualmente ou via AWS SSM pelo GitHub Actions do BDSD).
#
# O que este script faz:
#   1. Adquire lock exclusivo (flock) para evitar execucoes concorrentes.
#   2. (Opcional, somente manual) Com --reset-database --confirm-destroy,
#      derruba e recria o banco portal_b2b do zero (remove schemas legados).
#   3. Baixa o commit/branch exato do repositorio zzMaverick/BDSD.
#   4. Cria public.schema_migrations se nao existir.
#   5. Aplica baseline (01_estrutura.sql e 02_carga_perfis.sql) uma unica vez.
#   6. Aplica incrementalmente migrations/*.sql em ordem alfabetica, validando
#      checksums de migrations ja aplicadas.
#   7. Reaplica database/permissions/01_roles_e_permissoes.sql para garantir
#      que as 9 roles svc_* tenham acesso a quaisquer novas tabelas/sequences.
#
# Uso:
#   /opt/portal-b2b/scripts/aws-migrate-rds.sh [--ref <sha|branch>] [--repo <owner/repo>]
#   /opt/portal-b2b/scripts/aws-migrate-rds.sh --reset-database --confirm-destroy
# ==============================================================================

set -euo pipefail

APP_DIR="/opt/portal-b2b"
ENV_FILE="${APP_DIR}/.env"
ADMIN_ENV_FILE="${APP_DIR}/.env.admin"
PERMISSIONS_SQL="${APP_DIR}/database/permissions/01_roles_e_permissoes.sql"
LOCK_FILE="/tmp/portal-b2b-rds-migrate.lock"

BDSD_REPO="zzMaverick/BDSD"
BDSD_REF="main"
RESET_DATABASE=false
CONFIRM_DESTROY=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --ref)
      BDSD_REF="${2:?Informe uma ref (commit SHA, branch ou tag) apos --ref}"
      shift 2
      ;;
    --repo)
      BDSD_REPO="${2:?Informe owner/repo apos --repo}"
      shift 2
      ;;
    --reset-database)
      RESET_DATABASE=true
      shift
      ;;
    --confirm-destroy)
      CONFIRM_DESTROY=true
      shift
      ;;
    -h|--help)
      sed -n '2,25p' "$0"
      exit 0
      ;;
    *)
      echo "ERRO: Opcao desconhecida: $1" >&2
      exit 1
      ;;
  esac
done

if [[ "${RESET_DATABASE}" == "true" && "${CONFIRM_DESTROY}" != "true" ]]; then
  echo "ERRO: --reset-database exige tambem a flag --confirm-destroy para confirmar a destruicao do banco." >&2
  exit 1
fi

if [[ ! -f "${ENV_FILE}" ]]; then
  echo "ERRO: ${ENV_FILE} nao encontrado. Execute aws-sync-env.sh primeiro." >&2
  exit 1
fi

# Le variaveis de /opt/portal-b2b/.env.admin (segregado, RFI-09.1) com fallback para .env
get_env() {
  local val=""
  if [[ -f "${ADMIN_ENV_FILE}" ]]; then
    val=$(grep -E "^${1}=" "${ADMIN_ENV_FILE}" | head -n1 | cut -d'=' -f2- || true)
  fi
  if [[ -z "${val}" ]]; then
    val=$(grep -E "^${1}=" "${ENV_FILE}" | head -n1 | cut -d'=' -f2- || true)
  fi
  printf '%s' "${val}"
}

RDS_HOST=$(get_env "RDS_HOST")
DB_PORT=$(get_env "DB_PORT")
DB_NAME=$(get_env "DB_NAME")
DB_ADMIN_USER=$(get_env "DB_ADMIN_USER")
DB_ADMIN_PASSWORD=$(get_env "DB_ADMIN_PASSWORD")

DB_PORT="${DB_PORT:-5432}"
DB_NAME="${DB_NAME:-portal_b2b}"

if [[ -z "${RDS_HOST}" || -z "${DB_ADMIN_USER}" || -z "${DB_ADMIN_PASSWORD}" ]]; then
  echo "ERRO: RDS_HOST, DB_ADMIN_USER ou DB_ADMIN_PASSWORD ausentes em ${ENV_FILE}." >&2
  exit 1
fi

export PGHOST="${RDS_HOST}"
export PGPORT="${DB_PORT}"
export PGUSER="${DB_ADMIN_USER}"
export PGPASSWORD="${DB_ADMIN_PASSWORD}"
export PGSSLMODE="require"

# Lock exclusivo para evitar duas migrations simultaneas na app1
exec 200>"${LOCK_FILE}"
echo "==> Aguardando lock exclusivo (${LOCK_FILE})..."
flock -w 300 200

TMP_DIR=$(mktemp -d /tmp/bdsd-migrate.XXXXXX)
cleanup() {
  rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

# ------------------------------------------------------------------------------
# 1. Reset total opcional (uso exclusivo manual na transicao inicial)
# ------------------------------------------------------------------------------
if [[ "${RESET_DATABASE}" == "true" ]]; then
  echo "==> [RESET] Encerrando conexoes e recriando o banco '${DB_NAME}' do zero no RDS (${RDS_HOST})..."
  psql -X -v ON_ERROR_STOP=1 -d postgres \
    -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '${DB_NAME}' AND pid <> pg_backend_pid();" \
    -c "DROP DATABASE IF EXISTS \"${DB_NAME}\" WITH (FORCE);" \
    -c "CREATE DATABASE \"${DB_NAME}\";"
  echo "==> [RESET] Banco '${DB_NAME}' recriado limpo com sucesso."
fi

# ------------------------------------------------------------------------------
# 2. Baixar commit/branch exato do repositorio da equipe de BD
# ------------------------------------------------------------------------------
REPO_URL="https://github.com/${BDSD_REPO}.git"
echo "==> Baixando ${BDSD_REPO} @ ${BDSD_REF}..."
git init -q "${TMP_DIR}"
git -C "${TMP_DIR}" remote add origin "${REPO_URL}"
if ! git -C "${TMP_DIR}" fetch -q --depth 1 origin "${BDSD_REF}" 2>/dev/null; then
  git -C "${TMP_DIR}" fetch -q origin
  git -C "${TMP_DIR}" checkout -q "${BDSD_REF}"
else
  git -C "${TMP_DIR}" checkout -q FETCH_HEAD
fi
RESOLVED_SHA=$(git -C "${TMP_DIR}" rev-parse HEAD)
echo "==> Commit resolvido: ${RESOLVED_SHA}"

# ------------------------------------------------------------------------------
# 3. Garantir tabela de controle public.schema_migrations
# ------------------------------------------------------------------------------
echo "==> Garantindo tabela public.schema_migrations em ${DB_NAME}..."
psql -X -v ON_ERROR_STOP=1 -d "${DB_NAME}" <<'SQL'
CREATE TABLE IF NOT EXISTS public.schema_migrations (
    version     TEXT PRIMARY KEY,
    checksum    TEXT NOT NULL,
    git_ref     TEXT NOT NULL,
    applied_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
SQL

# Funcao auxiliar para escapar aspas simples em literais SQL
sql_escape() {
  printf '%s' "$1" | sed "s/'/''/g"
}

get_applied_checksum() {
  local version_esc
  version_esc=$(sql_escape "$1")
  psql -X -v ON_ERROR_STOP=1 -d "${DB_NAME}" -tAc \
    "SELECT checksum FROM public.schema_migrations WHERE version = '${version_esc}';"
}

record_migration() {
  local version_esc checksum_esc ref_esc
  version_esc=$(sql_escape "$1")
  checksum_esc=$(sql_escape "$2")
  ref_esc=$(sql_escape "$3")
  psql -X -v ON_ERROR_STOP=1 -d "${DB_NAME}" -c \
    "INSERT INTO public.schema_migrations (version, checksum, git_ref) VALUES ('${version_esc}', '${checksum_esc}', '${ref_esc}');"
}

run_sql_file() {
  local filepath="$1"
  # Se o arquivo ja declara BEGIN explicitamente, executa sem --single-transaction
  # para evitar aviso de transacao aninhada; caso contrario envolve em transacao unica.
  if grep -qiE '^[[:space:]]*BEGIN[[:space:]]*;' "${filepath}"; then
    psql -X -v ON_ERROR_STOP=1 -d "${DB_NAME}" -f "${filepath}"
  else
    psql -X -v ON_ERROR_STOP=1 --single-transaction -d "${DB_NAME}" -f "${filepath}"
  fi
}

# ------------------------------------------------------------------------------
# 4. Baseline obrigatorio (01_estrutura.sql e 02_carga_perfis.sql)
# ------------------------------------------------------------------------------
BASELINE_FILES=(
  "01_estrutura.sql"
  "02_carga_perfis.sql"
)

echo "==> Verificando baseline do BDSD..."
for rel_file in "${BASELINE_FILES[@]}"; do
  full_path="${TMP_DIR}/${rel_file}"
  if [[ ! -f "${full_path}" ]]; then
    echo "ERRO: Arquivo obrigatorio de baseline nao encontrado no repositorio: ${rel_file}" >&2
    exit 1
  fi

  file_sha=$(sha256sum "${full_path}" | awk '{print $1}')
  existing_sha=$(get_applied_checksum "${rel_file}")

  if [[ -n "${existing_sha}" ]]; then
    if [[ "${existing_sha}" != "${file_sha}" ]]; then
      echo "AVISO: Baseline '${rel_file}' ja foi aplicado anteriormente, mas seu conteudo mudou no Git." >&2
      echo "       Alteracoes em um banco ja criado devem ser feitas via novo arquivo em migrations/*.sql." >&2
    else
      echo "  [SKIP] ${rel_file} (ja aplicado)"
    fi
  else
    echo "  [APPLY] ${rel_file}..."
    run_sql_file "${full_path}"
    record_migration "${rel_file}" "${file_sha}" "${RESOLVED_SHA}"
    echo "  [OK]    ${rel_file}"
  fi
done

# ------------------------------------------------------------------------------
# 5. Migrations incrementais (migrations/*.sql em ordem alfabetica)
# ------------------------------------------------------------------------------
APPLIED_COUNT=0
if [[ -d "${TMP_DIR}/migrations" ]]; then
  echo "==> Verificando migrations incrementais em migrations/*.sql..."
  mapfile -t MIGRATION_FILES < <(find "${TMP_DIR}/migrations" -maxdepth 1 -type f -name '*.sql' | LC_ALL=C sort)

  if [[ ${#MIGRATION_FILES[@]} -eq 0 ]]; then
    echo "  (Nenhum arquivo .sql encontrado em migrations/)"
  fi

  for full_path in "${MIGRATION_FILES[@]}"; do
    base_name=$(basename "${full_path}")
    version_key="migrations/${base_name}"
    file_sha=$(sha256sum "${full_path}" | awk '{print $1}')
    existing_sha=$(get_applied_checksum "${version_key}")

    if [[ -n "${existing_sha}" ]]; then
      if [[ "${existing_sha}" != "${file_sha}" ]]; then
        echo "ERRO: Migration ja aplicada foi modificada: ${version_key}" >&2
        echo "      Esperado: ${existing_sha}" >&2
        echo "      Atual:    ${file_sha}" >&2
        echo "      Nunca edite uma migration ja aplicada na main; crie um novo arquivo numerado." >&2
        exit 1
      fi
      echo "  [SKIP] ${version_key} (ok)"
    else
      echo "  [APPLY] ${version_key}..."
      run_sql_file "${full_path}"
      record_migration "${version_key}" "${file_sha}" "${RESOLVED_SHA}"
      APPLIED_COUNT=$((APPLIED_COUNT + 1))
      echo "  [OK]    ${version_key}"
    fi
  done
else
  echo "==> Pasta migrations/ ainda nao existe em ${BDSD_REPO} (apenas baseline ativo)."
fi

# ------------------------------------------------------------------------------
# 6. Reaplicar permissoes das 9 roles svc_* no schema public
# ------------------------------------------------------------------------------
if [[ -f "${PERMISSIONS_SQL}" ]]; then
  echo "==> Reaplicando permissoes das roles svc_* (${PERMISSIONS_SQL})..."
  psql -X -v ON_ERROR_STOP=1 -d "${DB_NAME}" -f "${PERMISSIONS_SQL}"
else
  echo "AVISO: ${PERMISSIONS_SQL} nao encontrado; pulando reaplicacao de permissoes." >&2
fi

echo "==> Concluido! Migrations novas aplicadas nesta execucao: ${APPLIED_COUNT}."
echo "==> Resumo de public.schema_migrations:"
psql -X -v ON_ERROR_STOP=1 -d "${DB_NAME}" -c \
  "SELECT version, left(git_ref, 7) AS commit, to_char(applied_at AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI:SS UTC') AS applied_at FROM public.schema_migrations ORDER BY applied_at, version;"
