#!/usr/bin/env bash
# Portal del fork en AWS, sin AMI privada ni Elastic IP permanente.
#   bash scripts/aws/portal-demo.sh up
#   bash scripts/aws/portal-demo.sh status
#   bash scripts/aws/portal-demo.sh down --yes
# Conserva los buckets S3, el rol IAM, el grupo de seguridad y el presupuesto.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
ACTION="${1:-}"
if [[ "$ACTION" != up && "$ACTION" != status && "$ACTION" != down ]]; then
  echo 'Uso: portal-demo.sh up | status | down --yes' >&2
  exit 2
fi
if [[ "$ACTION" = down && "${2:-}" != --yes ]]; then
  echo 'Para eliminar definitivamente EC2, disco e IP: portal-demo.sh down --yes' >&2
  exit 2
fi

# Usa el SSO que ya existe en esta Mac, sin guardar claves ni cambiar ~/.aws/config.
TEMP_CONFIG=""
cleanup() { [ -z "$TEMP_CONFIG" ] || rm -f "$TEMP_CONFIG"; }
trap cleanup EXIT
if [ -z "${PORTAL_ADMIN_PROFILE:-}" ]; then
  TEMP_CONFIG="$(mktemp)"
  cat "${HOME}/.aws/config" > "$TEMP_CONFIG"
  cat >> "$TEMP_CONFIG" <<'EOF'

[profile mlops-p4-demo-admin]
sso_session = mlops
sso_account_id = 738154461779
sso_role_name = AdministratorAccess
region = us-east-1
output = json
EOF
  chmod 600 "$TEMP_CONFIG"
  export AWS_CONFIG_FILE="$TEMP_CONFIG"
  PORTAL_ADMIN_PROFILE=mlops-p4-demo-admin
fi
export AWS_PROFILE="$PORTAL_ADMIN_PROFILE" AWS_REGION=us-east-1 AWS_DEFAULT_REGION=us-east-1
if ! aws sts get-caller-identity >/dev/null 2>&1; then
  echo '[portal] Abriendo el inicio de sesión SSO de tu cuenta...'
  aws sso login --profile "$AWS_PROFILE"
fi
ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
[ "$ACCOUNT_ID" = 738154461779 ] || { echo "[portal] Cuenta inesperada: $ACCOUNT_ID" >&2; exit 1; }

NAME=mlops-p4-portal
INSTANCE_IDS="$(aws ec2 describe-instances \
  --filters Name=tag:Name,Values="$NAME" Name=instance-state-name,Values=pending,running,stopping,stopped \
  --query 'Reservations[].Instances[].InstanceId' --output text)"
if [[ "$INSTANCE_IDS" == *[[:space:]]* ]]; then
  echo '[portal] Hay más de una instancia con este nombre; revisa EC2 antes de continuar.' >&2
  exit 1
fi
INSTANCE_ID="${INSTANCE_IDS:-}"

case "$ACTION" in
  status)
    if [ -z "$INSTANCE_ID" ] || [ "$INSTANCE_ID" = None ]; then
      echo '[portal] No hay EC2 del portal.'
    else
      aws ec2 describe-instances --instance-ids "$INSTANCE_ID" \
        --query 'Reservations[0].Instances[0].[InstanceId,State.Name,PublicIpAddress]' --output text
    fi
    aws ec2 describe-addresses --filters Name=tag:Name,Values="$NAME" \
      --query 'Addresses[].[PublicIp,AllocationId]' --output text
    exit 0 ;;

  up)
    if [ -n "$INSTANCE_ID" ] && [ "$INSTANCE_ID" != None ]; then
      echo "[portal] Ya existe $INSTANCE_ID. Usa 'status' o 'down --yes' antes de recrear." >&2
      exit 1
    fi
    EIP="$(aws ec2 describe-addresses --filters Name=tag:Name,Values="$NAME" \
      --query 'Addresses[0].AllocationId' --output text)"
    [ "$EIP" = None ] || { echo "[portal] Quedó una Elastic IP ($EIP); libera la IP antes de recrear." >&2; exit 1; }
    IP="$(curl -fsS https://checkip.amazonaws.com | tr -d '[:space:]')"
    [[ "$IP" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || { echo '[portal] No pude obtener tu IPv4.' >&2; exit 1; }
    export EXPECTED_ACCOUNT_ID="$ACCOUNT_ID"
    export EDGE_CAPTURES_BUCKET="mlops-p4-edge-captures-$ACCOUNT_ID"
    export MODELS_BUCKET="mlops-p3-models-$ACCOUNT_ID"
    for bucket in "$EDGE_CAPTURES_BUCKET" "$MODELS_BUCKET"; do
      aws s3api head-bucket --bucket "$bucket" >/dev/null || {
        echo "[portal] Falta acceso al bucket requerido: $bucket" >&2
        exit 1
      }
    done
    export ALLOWED_CIDRS="$IP/32"
    export USE_EIP=0
    bash scripts/aws/portal-infra.sh
    bash scripts/aws/portal-allow-ip.sh heri "$ALLOWED_CIDRS"
    INSTANCE_ID="$(aws ec2 describe-instances \
      --filters Name=tag:Name,Values="$NAME" Name=instance-state-name,Values=pending,running \
      --query 'Reservations[0].Instances[0].InstanceId' --output text)"
    [ "$INSTANCE_ID" != None ] || { echo '[portal] No encontré la nueva EC2.' >&2; exit 1; }
    echo "[portal] Esperando a Session Manager y la construcción de Docker ($INSTANCE_ID)..."
    for attempt in $(seq 1 60); do
      ONLINE="$(aws ssm describe-instance-information --filters Key=InstanceIds,Values="$INSTANCE_ID" \
        --query 'InstanceInformationList[0].PingStatus' --output text)"
      [ "$ONLINE" = Online ] && break
      sleep 5
    done
    [ "${ONLINE:-}" = Online ] || { echo '[portal] Session Manager no quedó en línea.' >&2; exit 1; }
    COMMAND_ID="$(aws ssm send-command --instance-ids "$INSTANCE_ID" \
      --document-name AWS-RunShellScript --timeout-seconds 1800 \
      --parameters '{"commands":["for n in $(seq 1 150); do if [ -f /var/log/portal-bootstrap.done ]; then exit 0; fi; if [ -f /var/log/portal-bootstrap.failed ]; then tail -n 80 /var/log/portal-bootstrap.log; exit 1; fi; sleep 10; done; tail -n 80 /var/log/portal-bootstrap.log; exit 1"]}' \
      --query 'Command.CommandId' --output text)"
    for attempt in $(seq 1 180); do
      STATUS="$(aws ssm get-command-invocation --command-id "$COMMAND_ID" \
        --instance-id "$INSTANCE_ID" --query Status --output text 2>/dev/null || true)"
      case "$STATUS" in
        Success) break ;;
        Failed|TimedOut|Cancelled|DeliveryTimedOut|ExecutionTimedOut|Undeliverable|Terminated|InvalidPlatform|AccessDenied)
          aws ssm get-command-invocation --command-id "$COMMAND_ID" --instance-id "$INSTANCE_ID" \
            --query '[StandardOutputContent,StandardErrorContent]' --output text >&2
          echo "[portal] El arranque falló: $STATUS" >&2
          exit 1 ;;
      esac
      sleep 10
    done
    [ "${STATUS:-}" = Success ] || { echo '[portal] El arranque no terminó a tiempo.' >&2; exit 1; }
    bash scripts/aws/portal-allow-ip.sh heri
    PUBLIC_IP="$(aws ec2 describe-instances --instance-ids "$INSTANCE_ID" \
      --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)"
    [ "$PUBLIC_IP" != None ] || { echo '[portal] La EC2 no recibió IPv4 pública.' >&2; exit 1; }
    HTTP_CODE="$(curl -sS --max-time 15 -o /dev/null -w '%{http_code}' "http://$PUBLIC_IP/" || true)"
    [ "$HTTP_CODE" = 401 ] || { echo "[portal] HTTP externo: $HTTP_CODE (esperado 401)." >&2; exit 1; }
    echo "[portal] Listo: http://$PUBLIC_IP/"
    echo "[portal] Usuario: evaluador. Contraseña: EC2 > Connect > Session Manager; sudo sed -n 's/^PORTAL_PASSWORD=//p' /home/ec2-user/portal/.env"
    echo '[portal] Al acabar: bash scripts/aws/portal-demo.sh down --yes'
    ;;

  down)
    EIP_ALLOCATION="$(aws ec2 describe-addresses --filters Name=tag:Name,Values="$NAME" \
      --query 'Addresses[0].AllocationId' --output text)"
    if [ -n "$INSTANCE_ID" ] && [ "$INSTANCE_ID" != None ]; then
      PROJECT_TAG="$(aws ec2 describe-instances --instance-ids "$INSTANCE_ID" \
        --query 'Reservations[0].Instances[0].Tags[?Key==`project`].Value|[0]' --output text)"
      [ "$PROJECT_TAG" = mlops-p4 ] || {
        echo '[portal] La EC2 no tiene la etiqueta project=mlops-p4; no se tocará.' >&2
        exit 1
      }
      VOLUME_COUNT="$(aws ec2 describe-instances --instance-ids "$INSTANCE_ID" \
        --query 'length(Reservations[0].Instances[0].BlockDeviceMappings)' --output text)"
      [ "$VOLUME_COUNT" = 1 ] || {
        echo "[portal] La EC2 tiene $VOLUME_COUNT discos; no eliminaré recursos inesperados." >&2
        exit 1
      }
      DELETE_ON_TERMINATION="$(aws ec2 describe-instances --instance-ids "$INSTANCE_ID" \
        --query 'Reservations[0].Instances[0].BlockDeviceMappings[0].Ebs.DeleteOnTermination' --output text)"
      [ "$DELETE_ON_TERMINATION" = True ] || {
        echo '[portal] El disco no está marcado para borrarse con la EC2; revisa antes de eliminar.' >&2
        exit 1
      }
    fi
    if [ "$EIP_ALLOCATION" != None ]; then
      EIP_PROJECT_TAG="$(aws ec2 describe-addresses --allocation-ids "$EIP_ALLOCATION" \
        --query 'Addresses[0].Tags[?Key==`project`].Value|[0]' --output text)"
      [ "$EIP_PROJECT_TAG" = mlops-p4 ] || {
        echo '[portal] La Elastic IP no tiene la etiqueta project=mlops-p4; no se tocará.' >&2
        exit 1
      }
      EIP_INSTANCE="$(aws ec2 describe-addresses --allocation-ids "$EIP_ALLOCATION" \
        --query 'Addresses[0].InstanceId' --output text)"
      ASSOCIATION="$(aws ec2 describe-addresses --allocation-ids "$EIP_ALLOCATION" \
        --query 'Addresses[0].AssociationId' --output text)"
      if [ "$ASSOCIATION" != None ]; then
        [ "$EIP_INSTANCE" = "$INSTANCE_ID" ] || {
          echo '[portal] La Elastic IP está asociada a otro recurso; no se tocará.' >&2
          exit 1
        }
        aws ec2 disassociate-address --association-id "$ASSOCIATION"
      fi
      aws ec2 release-address --allocation-id "$EIP_ALLOCATION"
      echo '[portal] Elastic IP liberada.'
    fi
    if [ -n "$INSTANCE_ID" ] && [ "$INSTANCE_ID" != None ]; then
      VOLUME_ID="$(aws ec2 describe-instances --instance-ids "$INSTANCE_ID" \
        --query 'Reservations[0].Instances[0].BlockDeviceMappings[0].Ebs.VolumeId' --output text)"
      aws ec2 terminate-instances --instance-ids "$INSTANCE_ID" >/dev/null
      aws ec2 wait instance-terminated --instance-ids "$INSTANCE_ID"
      [ "$VOLUME_ID" = None ] || aws ec2 wait volume-deleted --volume-ids "$VOLUME_ID"
      echo "[portal] EC2 $INSTANCE_ID y disco $VOLUME_ID eliminados."
    fi
    echo '[portal] Se conservan los buckets S3, rol IAM, security group y presupuesto.'
    ;;
esac
