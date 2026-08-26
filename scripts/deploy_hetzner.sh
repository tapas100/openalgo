#!/usr/bin/env bash
set -Eeuo pipefail

# OpenAlgo one-shot/idempotent deployment for the shared ForgeOps Hetzner host.
# Run from the repository checkout:
#   sudo bash scripts/deploy_hetzner.sh

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEPLOY_ROOT="${DEPLOY_ROOT:-/opt/openalgo}"
IMAGE_NAME="${IMAGE_NAME:-openalgo}"
CONTAINER_NAME="${CONTAINER_NAME:-openalgo}"
DOMAIN="${DOMAIN:-openalgo.178.104.165.237.nip.io}"
APP_PORT="${APP_PORT:-5001}"
WS_PORT="${WS_PORT:-8766}"
INTERNAL_APP_PORT="${INTERNAL_APP_PORT:-5000}"
INTERNAL_WS_PORT="${INTERNAL_WS_PORT:-8765}"
WEBROOT="${WEBROOT:-/var/www/certbot}"
NGINX_CONFIG="${NGINX_CONFIG:-/etc/nginx/conf.d/openalgo-trading.conf}"

log() { printf '\n[%s] %s\n' "$(date '+%F %T')" "$*"; }
die() { printf '\nERROR: %s\n' "$*" >&2; exit 1; }

[[ "${EUID}" -eq 0 ]] || die "Run this script with sudo/root."
command -v docker >/dev/null 2>&1 || die "Docker is not installed."
command -v nginx >/dev/null 2>&1 || die "Nginx is not installed."
command -v curl >/dev/null 2>&1 || die "curl is not installed."
command -v openssl >/dev/null 2>&1 || die "openssl is not installed."
command -v ss >/dev/null 2>&1 || die "ss is not installed."

cd "${REPO_ROOT}"
[[ -f Dockerfile ]] || die "Dockerfile not found in ${REPO_ROOT}"
[[ -f start.sh ]] || die "start.sh not found in ${REPO_ROOT}"
[[ -f .sample.env ]] || die ".sample.env not found in ${REPO_ROOT}"

log "Preparing persistent OpenAlgo directories"
mkdir -p \
  "${DEPLOY_ROOT}/data/db" \
  "${DEPLOY_ROOT}/data/log" \
  "${DEPLOY_ROOT}/data/strategies" \
  "${DEPLOY_ROOT}/data/keys" \
  "${DEPLOY_ROOT}/data/tmp" \
  "${DEPLOY_ROOT}/releases" \
  "${WEBROOT}/.well-known/acme-challenge"

ENV_FILE="${DEPLOY_ROOT}/.env"
DOCKER_ENV_FILE="${DEPLOY_ROOT}/.docker.env"

if [[ ! -s "${ENV_FILE}" ]]; then
  log "Creating first OpenAlgo environment from .sample.env"
  cp .sample.env "${ENV_FILE}"
fi

# OpenAlgo's .env parser intentionally permits spaces around '='. Docker's
# --env-file parser does not: `KEY = value` is interpreted as a variable name
# containing whitespace. Keep the application .env untouched and generate a
# Docker-compatible copy for --env-file.
normalize_docker_env() {
  local src="$1" dst="$2"
  sed -E \
    's/^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*=[[:space:]]*/\1=/' \
    "${src}" > "${dst}"

  # Reject anything that Docker would interpret as a malformed variable name.
  if awk '
    /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
    /^[A-Za-z_][A-Za-z0-9_]*=/ { next }
    { bad=1; printf "Invalid Docker env-file line %d: %s\\n", NR, $0 > "/dev/stderr" }
    END { exit bad ? 1 : 0 }
  ' "${dst}"; then
    :
  else
    die "Generated ${DOCKER_ENV_FILE} is not valid for docker --env-file."
  fi
}

set_env() {
  local key="$1" value="$2"
  if grep -qE "^[[:space:]]*${key}[[:space:]]*=" "${ENV_FILE}"; then
    sed -i -E "s|^[[:space:]]*${key}[[:space:]]*=.*$|${key} = '${value}'|" "${ENV_FILE}"
  else
    printf "%s = '%s'\n" "${key}" "${value}" >> "${ENV_FILE}"
  fi
}

# Rotate the security placeholders only on first install. Never overwrite an
# existing real key on subsequent deployments.
if grep -qE '^APP_KEY[[:space:]]*=[[:space:]]*' "${ENV_FILE}" && \
   grep -qE "OPENALGO_PLACEHOLDER_APP_KEY|YOUR_APP_KEY|CHANGE_ME" "${ENV_FILE}"; then
  set_env APP_KEY "$(openssl rand -hex 32)"
fi
if grep -qE '^API_KEY_PEPPER[[:space:]]*=[[:space:]]*' "${ENV_FILE}" && \
   grep -qE "OPENALGO_PLACEHOLDER_API_KEY_PEPPER|YOUR_API_KEY_PEPPER|CHANGE_ME" "${ENV_FILE}"; then
  set_env API_KEY_PEPPER "$(openssl rand -hex 32)"
fi
if grep -qE '^FERNET_SALT[[:space:]]*=[[:space:]]*' "${ENV_FILE}" && \
   grep -qE "OPENALGO_PLACEHOLDER_FERNET_SALT|YOUR_FERNET_SALT|CHANGE_ME" "${ENV_FILE}"; then
  set_env FERNET_SALT "$(openssl rand -hex 32)"
fi

# Public URL/routing configuration. Broker credentials are deliberately not generated.
set_env HOST_SERVER "https://${DOMAIN}"
set_env WEBSOCKET_URL "wss://${DOMAIN}/ws"
set_env FLASK_HOST_IP "0.0.0.0"
set_env FLASK_PORT "${INTERNAL_APP_PORT}"
set_env WEBSOCKET_HOST "0.0.0.0"
set_env WEBSOCKET_PORT "${INTERNAL_WS_PORT}"
set_env CORS_ALLOWED_ORIGINS "https://${DOMAIN}"
set_env ZMQ_HOST "127.0.0.1"

chmod 600 "${ENV_FILE}"
normalize_docker_env "${ENV_FILE}" "${DOCKER_ENV_FILE}"
chmod 600 "${DOCKER_ENV_FILE}"

COMMIT="$(git rev-parse --short=12 HEAD)"
RELEASE="${DEPLOY_ROOT}/releases/$(date +%Y%m%d%H%M%S)-${COMMIT}"
mkdir -p "${RELEASE}"

log "Copying release ${COMMIT}"
tar --exclude='.git' --exclude='.env' --exclude='.docker.env' --exclude='db/*' --exclude='log/*' --exclude='tmp/*' --exclude='keys/*' -czf - . | tar -xzf - -C "${RELEASE}"

log "Building Docker image ${IMAGE_NAME}:${COMMIT}"
docker build --pull -t "${IMAGE_NAME}:${COMMIT}" -t "${IMAGE_NAME}:current" "${RELEASE}"

docker rm -f "${CONTAINER_NAME}" >/dev/null 2>&1 || true

if ss -lnt 2>/dev/null | grep -Eq ":(${APP_PORT}|${WS_PORT})[[:space:]]"; then
  ss -lntp 2>/dev/null || true
  die "OpenAlgo ports ${APP_PORT}/${WS_PORT} are already occupied."
fi

log "Starting OpenAlgo container"
docker run -d \
  --name "${CONTAINER_NAME}" \
  --restart unless-stopped \
  --shm-size=2g \
  --env-file "${DOCKER_ENV_FILE}" \
  -e PORT="${INTERNAL_APP_PORT}" \
  -e FLASK_HOST_IP=0.0.0.0 \
  -e WEBSOCKET_HOST=0.0.0.0 \
  -e WEBSOCKET_PORT="${INTERNAL_WS_PORT}" \
  -p "127.0.0.1:${APP_PORT}:${INTERNAL_APP_PORT}" \
  -p "127.0.0.1:${WS_PORT}:${INTERNAL_WS_PORT}" \
  -v "${ENV_FILE}:/app/.env" \
  -v "${DEPLOY_ROOT}/data/db:/app/db" \
  -v "${DEPLOY_ROOT}/data/log:/app/log" \
  -v "${DEPLOY_ROOT}/data/strategies:/app/strategies" \
  -v "${DEPLOY_ROOT}/data/keys:/app/keys" \
  -v "${DEPLOY_ROOT}/data/tmp:/app/tmp" \
  "${IMAGE_NAME}:${COMMIT}"

log "Waiting for OpenAlgo local health endpoint"
healthy=0
for _ in $(seq 1 90); do
  if curl -fsS --max-time 3 "http://127.0.0.1:${APP_PORT}/auth/check-setup" >/dev/null 2>&1; then
    healthy=1
    break
  fi
  sleep 2
done

if [[ "${healthy}" -ne 1 ]]; then
  docker ps -a --filter "name=^${CONTAINER_NAME}$" || true
  docker logs --tail 250 "${CONTAINER_NAME}" || true
  die "OpenAlgo did not pass the local health check."
fi

log "Writing an isolated Nginx vhost for ${DOMAIN}"
cat > "${NGINX_CONFIG}.tmp" <<NGINX_HTTP
server {
    listen 80;
    listen [::]:80;
    server_name ${DOMAIN};
    location ^~ /.well-known/acme-challenge/ {
        root ${WEBROOT};
        default_type text/plain;
        try_files \$uri =404;
    }
    location / { return 301 https://\$host\$request_uri; }
}
NGINX_HTTP

nginx -t
mv "${NGINX_CONFIG}.tmp" "${NGINX_CONFIG}"
systemctl reload nginx

if command -v certbot >/dev/null 2>&1 && [[ ! -s "/etc/letsencrypt/live/${DOMAIN}/fullchain.pem" ]]; then
  log "Requesting Let's Encrypt certificate for ${DOMAIN}"
  certbot certonly --webroot -w "${WEBROOT}" -d "${DOMAIN}" --non-interactive --agree-tos --register-unsafely-without-email
fi

CERT="/etc/letsencrypt/live/${DOMAIN}/fullchain.pem"
KEY="/etc/letsencrypt/live/${DOMAIN}/privkey.pem"
[[ -s "${CERT}" && -s "${KEY}" ]] || die "TLS certificate not available for ${DOMAIN}. Install certbot and ensure DNS points to this server."

cat > "${NGINX_CONFIG}.final" <<NGINX_FINAL
upstream openalgo_flask { server 127.0.0.1:${APP_PORT}; keepalive 64; }
upstream openalgo_websocket { server 127.0.0.1:${WS_PORT}; keepalive 64; }

server {
    listen 80;
    listen [::]:80;
    server_name ${DOMAIN};
    location ^~ /.well-known/acme-challenge/ { root ${WEBROOT}; try_files \$uri =404; }
    location / { return 301 https://\$host\$request_uri; }
}

server {
    listen 443 ssl;
    listen [::]:443 ssl;
    server_name ${DOMAIN};
    ssl_certificate ${CERT};
    ssl_certificate_key ${KEY};
    ssl_protocols TLSv1.2 TLSv1.3;
    client_max_body_size 50M;

    location = /ws {
        proxy_pass http://openalgo_websocket;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_read_timeout 86400s;
    }
    location /ws/ {
        proxy_pass http://openalgo_websocket/;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_read_timeout 86400s;
    }
    location /socket.io/ {
        proxy_pass http://openalgo_flask/socket.io/;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_read_timeout 86400s;
        proxy_send_timeout 86400s;
        proxy_buffering off;
    }
    location / {
        proxy_pass http://openalgo_flask;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_buffering off;
        proxy_read_timeout 90s;
    }
}
NGINX_FINAL

nginx -t
mv "${NGINX_CONFIG}.final" "${NGINX_CONFIG}"
nginx -t
systemctl reload nginx

log "Verifying the exact OpenAlgo hostname"
curl -fsS --resolve "${DOMAIN}:443:127.0.0.1" "https://${DOMAIN}/auth/check-setup" >/dev/null || {
  nginx -T 2>/dev/null | grep -A3 -B3 "server_name ${DOMAIN}" || true
  die "OpenAlgo HTTPS hostname verification failed."
}

ln -sfn "${RELEASE}" "${DEPLOY_ROOT}/current"
find "${DEPLOY_ROOT}/releases" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %p\n' | sort -nr | tail -n +6 | cut -d' ' -f2- | xargs -r rm -rf
docker image prune -f >/dev/null 2>&1 || true

log "Deployment complete"
echo "OpenAlgo: https://${DOMAIN}/"
echo "WebSocket: wss://${DOMAIN}/ws"
echo "Container: ${CONTAINER_NAME}"
echo "HTTP bound privately to 127.0.0.1:${APP_PORT}"
echo "WebSocket bound privately to 127.0.0.1:${WS_PORT}"
