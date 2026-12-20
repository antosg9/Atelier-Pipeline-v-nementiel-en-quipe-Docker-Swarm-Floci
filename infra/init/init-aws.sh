#!/usr/bin/env bash
# Crée les ressources AWS du contrat dans Floci. IDEMPOTENT : peut être relancé sans erreur.
# Exécuté par le service `init` (image amazon/aws-cli) avec AWS_ENDPOINT_URL=http://floci:4566.
set -euo pipefail

BUCKET_NAME="${BUCKET_NAME:-uploads}"
QUEUE_NAME="${QUEUE_NAME:-jobs}"
DLQ_NAME="${QUEUE_NAME}-dlq"
TABLE_NAME="${TABLE_NAME:-results}"

# En mode Swarm, les identifiants arrivent par Docker secrets (comme pour l'API et le worker)
[ -f /run/secrets/aws_access_key_id ] && AWS_ACCESS_KEY_ID="$(cat /run/secrets/aws_access_key_id)"
[ -f /run/secrets/aws_secret_access_key ] && AWS_SECRET_ACCESS_KEY="$(cat /run/secrets/aws_secret_access_key)"
export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_PAGER=""

: "${AWS_ENDPOINT_URL:?endpoint Floci requis}"
aws() { command aws --endpoint-url "$AWS_ENDPOINT_URL" --cli-connect-timeout 2 --cli-read-timeout 5 "$@"; }
export AWS_MAX_ATTEMPTS=2 AWS_EC2_METADATA_DISABLED=true

echo "==> Attente de Floci sur ${AWS_ENDPOINT_URL}"
for _ in $(seq 1 30); do
  if aws s3api list-buckets >/dev/null 2>&1; then break; fi
  sleep 2
done
aws s3api list-buckets >/dev/null
aws s3api head-bucket --bucket "$BUCKET_NAME" >/dev/null 2>&1 \
  || aws s3api create-bucket --bucket "$BUCKET_NAME" >/dev/null

dlq=$(aws sqs create-queue --queue-name "$DLQ_NAME" --query QueueUrl --output text)
arn=$(aws sqs get-queue-attributes --queue-url "$dlq" --attribute-names QueueArn --query Attributes.QueueArn --output text)
queue=$(aws sqs create-queue --queue-name "$QUEUE_NAME" --query QueueUrl --output text)
attributes=$(printf '%s%s%s' '{"VisibilityTimeout":"120","RedrivePolicy":"{\"deadLetterTargetArn\":\"' "$arn" '\",\"maxReceiveCount\":3}"}')
aws sqs set-queue-attributes --queue-url "$queue" --attributes "$attributes"

if ! aws dynamodb describe-table --table-name "$TABLE_NAME" >/dev/null 2>&1; then
  aws dynamodb create-table --table-name "$TABLE_NAME" \
    --attribute-definitions AttributeName=job_id,AttributeType=S \
    --key-schema AttributeName=job_id,KeyType=HASH --billing-mode PAY_PER_REQUEST >/dev/null
fi
aws dynamodb wait table-exists --table-name "$TABLE_NAME"

echo "==> Init terminée"
