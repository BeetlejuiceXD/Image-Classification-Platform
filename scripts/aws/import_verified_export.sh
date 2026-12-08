#!/usr/bin/env bash
# Importa la exportación verificada de Karen en la cuenta destino.
# Reutiliza solo el bucket DVC creado en este proceso, previa prueba de vaciedad.
# Uso: AWS_PROFILE=<perfil-destino> bash scripts/aws/import_verified_export.sh <export-mlops>
# Requiere la herramienta rebind_model_registries.py de este fork. No despliega EC2.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
EXP="$(cd "${1:?Indica la carpeta export-mlops}" && pwd)"
ACCOUNT=738154461779
: "${AWS_PROFILE:?Define AWS_PROFILE con un perfil de la cuenta destino}"
export AWS_PAGER="" AWS_REGION=us-east-1 AWS_DEFAULT_REGION=us-east-1

actual="$(aws sts get-caller-identity --query Account --output text)"
[[ "$actual" == "$ACCOUNT" ]] || { echo "Cuenta AWS incorrecta: $actual" >&2; exit 1; }
[[ -f "$EXP/SHA256SUMS" ]] || { echo "Falta SHA256SUMS" >&2; exit 1; }
for p in dvc-cache modelos capturas/edge-captures/v1/images capturas/edge-captures/v1/events; do
  [[ -d "$EXP/$p" ]] || { echo "Falta $EXP/$p" >&2; exit 1; }
done

echo "Verificando SHA-256 de la exportación..."
(cd "$EXP" && shasum -a 256 -c SHA256SUMS --quiet)

DVC="mlops-p2-dvc-cache-$ACCOUNT"
MODELS="mlops-p3-models-$ACCOUNT"
CAPS="mlops-p4-edge-captures-$ACCOUNT"

# HeadBucket devuelve 404 si el nombre no existe y 403 si existe sin acceso;
# ante cualquier respuesta distinta de 404 se aborta. El único bucket que se
# permite reutilizar es el DVC vacío que este proceso creó antes de perder permisos.
for bucket in "$DVC" "$MODELS" "$CAPS"; do
  if error="$(aws s3api head-bucket --bucket "$bucket" --expected-bucket-owner "$ACCOUNT" 2>&1)"; then
    if [[ "$bucket" != "$DVC" ]]; then
      echo "Ya existe $bucket; revisa su estado antes de continuar." >&2
      exit 1
    fi
    echo "Comprobando que $DVC está vacío..."
    count="$(aws s3api list-objects-v2 --bucket "$DVC" --max-keys 1 --query KeyCount --output text)"
    [[ "$count" == "0" ]] || { echo "El bucket DVC contiene objetos; abortando." >&2; exit 1; }
    versions="$(aws s3api list-object-versions --bucket "$DVC" --max-items 1 --output json)"
    python3 - "$versions" <<'PY'
import json,sys
result=json.loads(sys.argv[1])
if result.get('Versions') or result.get('DeleteMarkers'):
    raise SystemExit('El bucket DVC contiene versiones o delete markers; abortando.')
PY
    if policy_error="$(aws s3api get-bucket-policy --bucket "$DVC" 2>&1)"; then
      echo "El bucket DVC ya tiene una política; revisa antes de continuar." >&2
      exit 1
    elif [[ "$policy_error" != *"NoSuchBucketPolicy"* ]]; then
      echo "No se pudo comprobar la política del bucket DVC: $policy_error" >&2
      exit 1
    fi
  elif [[ "$error" != *"(404)"* ]]; then
    echo "No se pudo determinar si $bucket está libre: $error" >&2
    exit 1
  fi
done

for bucket in "$DVC" "$MODELS" "$CAPS"; do
  if [[ "$bucket" == "$DVC" ]]; then
    echo "Configurando $bucket existente..."
  else
    echo "Creando $bucket..."
    aws s3api create-bucket --bucket "$bucket" >/dev/null
  fi
  aws s3api put-public-access-block --bucket "$bucket" --public-access-block-configuration \
    BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
  aws s3api put-bucket-encryption --bucket "$bucket" --server-side-encryption-configuration \
    '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'
  aws s3api put-bucket-versioning --bucket "$bucket" --versioning-configuration Status=Enabled
  policy="$(mktemp)"
  python3 - "$bucket" "$policy" <<'PY'
import json,sys
bucket,path=sys.argv[1:]
policy={"Version":"2012-10-17","Statement":[{"Sid":"DenyInsecureTransport","Effect":"Deny","Principal":"*","Action":"s3:*","Resource":[f"arn:aws:s3:::{bucket}",f"arn:aws:s3:::{bucket}/*"],"Condition":{"Bool":{"aws:SecureTransport":"false"}}}]}
with open(path,'w',encoding='utf-8') as f: json.dump(policy,f)
PY
  aws s3api put-bucket-policy --bucket "$bucket" --policy "file://$policy"
  rm -f "$policy"
done

echo "Subiendo DVC..."
aws s3 sync "$EXP/dvc-cache" "s3://$DVC" --exclude '.DS_Store' --only-show-errors
echo "Subiendo modelos..."
aws s3 sync "$EXP/modelos" "s3://$MODELS" --exclude '.DS_Store' --only-show-errors
echo "Subiendo imágenes y después eventos..."
aws s3 cp "$EXP/capturas/edge-captures/v1/images" "s3://$CAPS/edge-captures/v1/images" \
  --recursive --exclude '*' --include '*.jpg' --content-type image/jpeg --only-show-errors
aws s3 cp "$EXP/capturas/edge-captures/v1/events" "s3://$CAPS/edge-captures/v1/events" \
  --recursive --exclude '*' --include '*.json' --content-type application/json --only-show-errors

python3 "$ROOT/scripts/aws/rebind_model_registries.py" \
  --profile "$AWS_PROFILE" --account-id "$ACCOUNT" --bucket "$MODELS" --write
echo "Datos subidos y modelos verificados. Comprueba DVC y capturas antes del despliegue."
