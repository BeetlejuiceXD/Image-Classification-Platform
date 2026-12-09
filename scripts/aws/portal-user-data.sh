#!/bin/bash
# User data de la EC2 del portal: instala Docker, clona este fork y levanta
# Compose. No conserva contraseñas ni datos privados en Git/AMI.
# Registro: /var/log/portal-bootstrap.log
set -euo pipefail
exec > >(tee -a /var/log/portal-bootstrap.log) 2>&1
trap 'status=$?; if [ "$status" -ne 0 ]; then touch /var/log/portal-bootstrap.failed; fi' EXIT

COMPOSE_VERSION=v2.29.7
BUILDX_VERSION=v0.17.1

dnf install -y docker git
systemctl enable --now docker
usermod -aG docker ec2-user

PLUGINS=/usr/local/lib/docker/cli-plugins
mkdir -p "$PLUGINS"
curl -fsSL -o "$PLUGINS/docker-compose" \
  "https://github.com/docker/compose/releases/download/${COMPOSE_VERSION}/docker-compose-linux-x86_64"
curl -fsSL -o "$PLUGINS/docker-buildx" \
  "https://github.com/docker/buildx/releases/download/${BUILDX_VERSION}/buildx-${BUILDX_VERSION}.linux-amd64"
chmod +x "$PLUGINS/docker-compose" "$PLUGINS/docker-buildx"

docker --version
docker compose version
git --version

# La primera construcción de ml-api instala torch y puede requerir swap.
if ! swapon --show=NAME | grep -q /swapfile; then
  fallocate -l 2G /swapfile
  chmod 600 /swapfile
  mkswap /swapfile >/dev/null
  swapon /swapfile
  grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi

ACCOUNT_ID=""
for attempt in $(seq 1 12); do
  ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text 2>/dev/null || true)"
  [ -z "$ACCOUNT_ID" ] || break
  sleep 5
done
[ -n "$ACCOUNT_ID" ] || { echo '[portal] El rol de instancia aún no tiene credenciales.' >&2; exit 1; }
REPO=https://github.com/BeetlejuiceXD/Image-Classification-Platform.git
PORTAL_DIR=/home/ec2-user/portal
git clone "$REPO" "$PORTAL_DIR"
echo "[portal] Fork: $(git -C "$PORTAL_DIR" rev-parse --short HEAD)"
chown -R ec2-user:ec2-user "$PORTAL_DIR"
cd "$PORTAL_DIR"

# Credenciales nuevas para cada instalación; no se imprimen en el log.
umask 077
cat > .env <<EOF
MARIADB_ROOT_PASSWORD=$(openssl rand -hex 32)
MINIO_ROOT_USER=portal
MINIO_ROOT_PASSWORD=$(openssl rand -hex 32)
AWS_PROFILE=sin-sso
EDGE_CAPTURES_BUCKET=mlops-p4-edge-captures-${ACCOUNT_ID}
PORTAL_USER=evaluador
PORTAL_PASSWORD=$(openssl rand -hex 24)
EOF
chown ec2-user:ec2-user .env
chmod 600 .env

if ! docker compose -f docker-compose.yml -f docker-compose.aws.yml up -d --build \
    > /var/log/portal-deploy.log 2>&1; then
  tail -n 80 /var/log/portal-deploy.log
  exit 1
fi

# Exigir que el portal y la API estén sanos antes de marcar el despliegue listo.
PASSWORD="$(sed -n 's/^PORTAL_PASSWORD=//p' .env)"
for attempt in $(seq 1 36); do
  code="$(curl -sS --max-time 10 -u "evaluador:$PASSWORD" -o /dev/null \
    -w '%{http_code}' http://127.0.0.1/ml-api/health || true)"
  if [ "$code" = 200 ]; then
    for path in / /api/health /ml-api/models '/ml-api/edge/captures?limit=1'; do
      code="$(curl -sS --max-time 20 -u "evaluador:$PASSWORD" -o /dev/null \
        -w '%{http_code}' "http://127.0.0.1$path" || true)"
      [ "$code" = 200 ] || { echo "[portal] $path devolvió HTTP $code" >&2; exit 1; }
    done
    code="$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' http://127.0.0.1/ || true)"
    [ "$code" = 401 ] || { echo "[portal] basic auth devolvió HTTP $code (esperado 401)" >&2; exit 1; }
    echo '[portal] Portal, API, modelos y capturas: 200; basic auth: 401.'
    touch /var/log/portal-bootstrap.done
    exit 0
  fi
  sleep 10
done
echo '[portal] ml-api no quedó sano; últimos logs:' >&2
docker logs --tail 60 portal-ml-api-1 >&2 || true
exit 1
