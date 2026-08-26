pipeline {
    agent any

    options {
        timestamps()
        disableConcurrentBuilds()
        skipDefaultCheckout(true)
        buildDiscarder(logRotator(numToKeepStr: '20'))
    }

    environment {
        DEPLOY_ROOT = '/opt/openalgo'
        IMAGE_NAME = 'openalgo'
        CONTAINER_NAME = 'openalgo'
        HOST = '178.104.165.237'
        USER = 'forgeops'
        SSH_PORT = '22'
        APP_PORT = '5001'
        WS_PORT = '8766'
        INTERNAL_APP_PORT = '5000'
        INTERNAL_WS_PORT = '8765'
        DOMAIN = 'openalgo.178.104.165.237.nip.io'
        CERTBOT_WEBROOT = '/var/www/certbot'
        NGINX_CONFIG = '/etc/nginx/conf.d/openalgo-trading.conf'
    }

    stages {
        stage('Checkout') {
            steps {
                checkout scm
                sh 'git rev-parse HEAD && echo "Branch: ${BRANCH_NAME}"'
            }
        }

        stage('Validate') {
            steps {
                sh '''
                    set -eu
                    test -f Dockerfile
                    test -f start.sh
                    test -f .sample.env
                    echo "OpenAlgo deployment files validated."
                '''
            }
        }

        stage('PR Validation') {
            when { expression { return env.CHANGE_ID?.trim() } }
            steps {
                echo "PR ${env.CHANGE_ID} validated. Production deployment skipped."
            }
        }

        stage('Deploy to Hetzner') {
            when { expression { return env.BRANCH_NAME == 'main' && !env.CHANGE_ID?.trim() } }
            steps {
                sshagent(credentials: ['hetzner-ssh-key']) {
                    sh '''
                        set -eu
                        SSH_OPTS="-p ${SSH_PORT} -o StrictHostKeyChecking=accept-new -o ConnectTimeout=20"
                        TARGET="${USER}@${HOST}"
                        COMMIT="$(git rev-parse --short=12 HEAD)"
                        RELEASE="${DEPLOY_ROOT}/releases/${BUILD_NUMBER}-${COMMIT}"

                        echo "Deploying OpenAlgo ${COMMIT} to ${TARGET}"
                        ssh ${SSH_OPTS} "${TARGET}" "command -v docker; command -v nginx; command -v certbot || true; mkdir -p '${RELEASE}' '${DEPLOY_ROOT}/releases' '${DEPLOY_ROOT}/data/db' '${DEPLOY_ROOT}/data/log' '${DEPLOY_ROOT}/data/strategies' '${DEPLOY_ROOT}/data/keys' '${DEPLOY_ROOT}/data/tmp' '${CERTBOT_WEBROOT}/.well-known/acme-challenge'"

                        tar --exclude='.git' --exclude='.env' --exclude='db/*' --exclude='log/*' --exclude='tmp/*' --exclude='keys/*' -czf - . \\
                          | ssh ${SSH_OPTS} "${TARGET}" "tar -xzf - -C '${RELEASE}'"

                        ssh ${SSH_OPTS} "${TARGET}" "bash -s" <<REMOTE
set -eu
RELEASE='${RELEASE}'
DEPLOY_ROOT='${DEPLOY_ROOT}'
IMAGE_NAME='${IMAGE_NAME}'
CONTAINER_NAME='${CONTAINER_NAME}'
APP_PORT='${APP_PORT}'
WS_PORT='${WS_PORT}'
INTERNAL_APP_PORT='${INTERNAL_APP_PORT}'
INTERNAL_WS_PORT='${INTERNAL_WS_PORT}'
DOMAIN='${DOMAIN}'
WEBROOT='${CERTBOT_WEBROOT}'
NGINX_CONFIG='${NGINX_CONFIG}'
COMMIT='${COMMIT}'

cd "\$RELEASE"

if ! command -v docker >/dev/null 2>&1; then
    curl -fsSL https://get.docker.com | sh
fi
if ! command -v nginx >/dev/null 2>&1; then
    apt-get update -y && apt-get install -y nginx
fi
if ! command -v certbot >/dev/null 2>&1; then
    apt-get update -y && apt-get install -y certbot
fi

mkdir -p "\${DEPLOY_ROOT}/data/db" "\${DEPLOY_ROOT}/data/log" "\${DEPLOY_ROOT}/data/strategies" "\${DEPLOY_ROOT}/data/keys" "\${DEPLOY_ROOT}/data/tmp" "\${WEBROOT}/.well-known/acme-challenge"

# First deployment: create a safe local .env from the repository template.
# No broker credentials are invented; they can be configured in OpenAlgo later.
if [ ! -s "\${DEPLOY_ROOT}/.env" ]; then
    cp .sample.env "\${DEPLOY_ROOT}/.env"
    APP_KEY=\$(python3 -c "import secrets; print(secrets.token_hex(32))")
    API_KEY_PEPPER=\$(python3 -c "import secrets; print(secrets.token_hex(32))")
    sed -i -E "s|^APP_KEY[[:space:]]*=.*$|APP_KEY = '\${APP_KEY}'|" "\${DEPLOY_ROOT}/.env"
    sed -i -E "s|^API_KEY_PEPPER[[:space:]]*=.*$|API_KEY_PEPPER = '\${API_KEY_PEPPER}'|" "\${DEPLOY_ROOT}/.env"
fi

set_env() {
    key="$1"; value="$2"; file="\${DEPLOY_ROOT}/.env"
    if grep -qE "^\${key}[[:space:]]*=" "\${file}"; then
        sed -i -E "s|^\${key}[[:space:]]*=.*$|\${key} = '\${value}'|" "\${file}"
    else
        printf '%s = '\''%s'\''\\n' "\${key}" "\${value}" >> "\${file}"
    fi
}

set_env HOST_SERVER "https://\${DOMAIN}"
set_env WEBSOCKET_URL "wss://\${DOMAIN}/ws"
set_env FLASK_HOST_IP '0.0.0.0'
set_env FLASK_PORT "\${INTERNAL_APP_PORT}"
set_env WEBSOCKET_HOST '0.0.0.0'
set_env WEBSOCKET_PORT "\${INTERNAL_WS_PORT}"
set_env TRUST_PROXY_HEADERS 'TRUE'
set_env CORS_ALLOWED_ORIGINS "https://\${DOMAIN}"
set_env ZMQ_HOST '127.0.0.1'

chown 1000:1000 "\${DEPLOY_ROOT}/.env" || true
chmod 600 "\${DEPLOY_ROOT}/.env"
chown -R 1000:1000 "\${DEPLOY_ROOT}/data" || true

# OpenAlgo's start.sh uses PORT for the gunicorn listener, so set it explicitly.
docker build --pull --tag "\${IMAGE_NAME}:\${COMMIT}" --tag "\${IMAGE_NAME}:current" .
docker rm -f "\${CONTAINER_NAME}" 2>/dev/null || true

if ss -lnt 2>/dev/null | grep -Eq ":(\${APP_PORT}|\${WS_PORT})[[:space:]]"; then
    echo "ERROR: OpenAlgo host ports \${APP_PORT}/\${WS_PORT} are already occupied."
    ss -lntp 2>/dev/null || true
    exit 1
fi

docker run -d \\
  --name "\${CONTAINER_NAME}" \\
  --restart unless-stopped \\
  --shm-size=2g \\
  --env-file "\${DEPLOY_ROOT}/.env" \\
  -e PORT=\${INTERNAL_APP_PORT} \\
  -e FLASK_HOST_IP=0.0.0.0 \\
  -e WEBSOCKET_HOST=0.0.0.0 \\
  -e WEBSOCKET_PORT=\${INTERNAL_WS_PORT} \\
  -p 127.0.0.1:\${APP_PORT}:\${INTERNAL_APP_PORT} \\
  -p 127.0.0.1:\${WS_PORT}:\${INTERNAL_WS_PORT} \\
  -v "\${DEPLOY_ROOT}/.env:/app/.env" \\
  -v "\${DEPLOY_ROOT}/data/db:/app/db" \\
  -v "\${DEPLOY_ROOT}/data/log:/app/log" \\
  -v "\${DEPLOY_ROOT}/data/strategies:/app/strategies" \\
  -v "\${DEPLOY_ROOT}/data/keys:/app/keys" \\
  -v "\${DEPLOY_ROOT}/data/tmp:/app/tmp" \\
  "\${IMAGE_NAME}:\${COMMIT}"

for i in \$(seq 1 90); do
    if curl -fsS --max-time 3 "http://127.0.0.1:\${APP_PORT}/auth/check-setup" >/dev/null 2>&1; then
        echo 'OpenAlgo local health check passed.'
        break
    fi
    if [ "\$i" -eq 90 ]; then
        echo 'OpenAlgo failed local health check.'
        docker ps -a --filter "name=^\${CONTAINER_NAME}\$" || true
        docker logs --tail 250 "\${CONTAINER_NAME}" || true
        exit 1
    fi
    sleep 2
done

# Exact hostname vhost; it does not modify the existing Jenkins/Tapo default vhost.
cat > "\${NGINX_CONFIG}.tmp" <<NGINX_HTTP
server {
    listen 80;
    listen [::]:80;
    server_name \${DOMAIN};
    location ^~ /.well-known/acme-challenge/ {
        root \${WEBROOT};
        default_type text/plain;
        try_files \$uri =404;
    }
    location / { return 301 https://\$host\$request_uri; }
}
NGINX_HTTP
nginx -t
mv "\${NGINX_CONFIG}.tmp" "\${NGINX_CONFIG}"
systemctl reload nginx

if [ ! -s "/etc/letsencrypt/live/\${DOMAIN}/fullchain.pem" ]; then
    certbot certonly --webroot -w "\${WEBROOT}" -d "\${DOMAIN}" --non-interactive --agree-tos --register-unsafely-without-email
fi

CERT="/etc/letsencrypt/live/\${DOMAIN}/fullchain.pem"
KEY="/etc/letsencrypt/live/\${DOMAIN}/privkey.pem"
test -s "\${CERT}" && test -s "\${KEY}"

cat > "\${NGINX_CONFIG}.final" <<NGINX_FINAL
upstream openalgo_flask { server 127.0.0.1:\${APP_PORT}; keepalive 64; }
upstream openalgo_websocket { server 127.0.0.1:\${WS_PORT}; keepalive 64; }

server {
    listen 80;
    listen [::]:80;
    server_name \${DOMAIN};
    location ^~ /.well-known/acme-challenge/ { root \${WEBROOT}; try_files \$uri =404; }
    location / { return 301 https://\$host\$request_uri; }
}

server {
    listen 443 ssl;
    listen [::]:443 ssl;
    server_name \${DOMAIN};
    ssl_certificate \${CERT};
    ssl_certificate_key \${KEY};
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
mv "\${NGINX_CONFIG}.final" "\${NGINX_CONFIG}"
nginx -t
systemctl reload nginx

# Confirm this exact hostname is no longer handled by the existing default vhost.
curl -fsS --resolve "\${DOMAIN}:443:127.0.0.1" "https://\${DOMAIN}/auth/check-setup" >/dev/null
printf '\n=== OpenAlgo deployment verified ===\\n'
docker ps --filter "name=^\${CONTAINER_NAME}\$"
nginx -T 2>/dev/null | grep -A2 -B2 "server_name \${DOMAIN}" || true
printf 'HTTPS: https://\${DOMAIN}/\\n'
printf 'WebSocket: wss://\${DOMAIN}/ws\\n'

ln -sfn "\${RELEASE}" "\${DEPLOY_ROOT}/current"
find "\${DEPLOY_ROOT}/releases" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %p\\n' | sort -nr | tail -n +6 | cut -d' ' -f2- | xargs -r rm -rf
docker image prune -f >/dev/null 2>&1 || true
REMOTE
                    '''
                }
            }
        }
    }

    post {
        success {
            script {
                if (env.CHANGE_ID) {
                    echo "PR ${env.CHANGE_ID} validated; production deployment skipped."
                } else if (env.BRANCH_NAME == 'main') {
                    echo 'OpenAlgo production deployment completed successfully.'
                }
            }
        }
        failure {
            echo 'OpenAlgo CI/CD failed. Check the Jenkins console output.'
        }
    }
}
