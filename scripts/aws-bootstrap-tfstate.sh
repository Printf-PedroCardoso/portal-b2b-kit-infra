#!/usr/bin/env bash
# ==============================================================================
# Bootstrap do Backend Remoto S3 + DynamoDB Lock do Terraform (INF-11, RES-10)
# Cria bucket S3 versionado, criptografado e privado + tabela DynamoDB de lock.
#
# Uso:
#   ./scripts/aws-bootstrap-tfstate.sh <integracao|hml|prod> [AWS_REGION]
# ==============================================================================

set -euo pipefail

ENVIRONMENT="${1:?Informe o ambiente: integracao | hml | prod}"
AWS_REGION="${2:-us-east-2}"
PROJECT_NAME="portal-b2b"
BUCKET_NAME="${PROJECT_NAME}-terraform-state-${ENVIRONMENT}"
LOCK_TABLE="${PROJECT_NAME}-terraform-locks-${ENVIRONMENT}"

echo "==> Provisionando backend remoto Terraform para '${ENVIRONMENT}' em ${AWS_REGION}..."

# 1. Bucket S3 (com versionamento, criptografia SSE-S3 e bloqueio total de acesso público)
if aws s3api head-bucket --bucket "${BUCKET_NAME}" 2>/dev/null; then
  echo "    Bucket S3 '${BUCKET_NAME}' já existe."
else
  if [[ "${AWS_REGION}" == "us-east-1" ]]; then
    aws s3api create-bucket --bucket "${BUCKET_NAME}" --region "${AWS_REGION}"
  else
    aws s3api create-bucket \
      --bucket "${BUCKET_NAME}" \
      --region "${AWS_REGION}" \
      --create-bucket-configuration LocationConstraint="${AWS_REGION}"
  fi
  echo "    Bucket S3 '${BUCKET_NAME}' criado."
fi

aws s3api put-bucket-versioning \
  --bucket "${BUCKET_NAME}" \
  --versioning-configuration Status=Enabled

aws s3api put-bucket-encryption \
  --bucket "${BUCKET_NAME}" \
  --server-side-encryption-configuration '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'

aws s3api put-public-access-block \
  --bucket "${BUCKET_NAME}" \
  --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true

# 2. Tabela DynamoDB de lock
if aws dynamodb describe-table --table-name "${LOCK_TABLE}" --region "${AWS_REGION}" >/dev/null 2>&1; then
  echo "    Tabela DynamoDB '${LOCK_TABLE}' já existe."
else
  aws dynamodb create-table \
    --region "${AWS_REGION}" \
    --table-name "${LOCK_TABLE}" \
    --attribute-definitions AttributeName=LockID,AttributeType=S \
    --key-schema AttributeName=LockID,KeyType=HASH \
    --billing-mode PAY_PER_REQUEST \
    --tags Key=Projeto,Value="${PROJECT_NAME}" Key=Ambiente,Value="${ENVIRONMENT}" Key=Responsavel,Value="Equipe Infraestrutura"
  aws dynamodb wait table-exists --region "${AWS_REGION}" --table-name "${LOCK_TABLE}"
  echo "    Tabela DynamoDB '${LOCK_TABLE}' criada."
fi

echo ""
echo "==> Backend pronto! Agora ative em terraform/envs/${ENVIRONMENT}:"
echo "    cp terraform/envs/${ENVIRONMENT}/backend.tf.example terraform/envs/${ENVIRONMENT}/backend.tf"
echo "    cd terraform/envs/${ENVIRONMENT} && terraform init -migrate-state"
