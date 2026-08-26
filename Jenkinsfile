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
        APP_PORT = '5001'
        WS_PORT = '8766'
        INTERNAL_APP_PORT = '5000'
        INTERNAL_WS_PORT = '8765'
        OPENALGO_DOMAIN = 'openalgo.178.104.165.237.nip.io'
        CERTBOT_WEBROOT = '/var/www/certbot'
        NGINX_CONFIG = '/etc/nginx/conf.d/openalgo-trading.conf'
    }

    stages {
        stage('Checkout') {
            steps {
                checkout scm
                sh 'git status --short && echo "Commit: $(git rev-parse HEAD)" && echo "Branch: ${BRANCH_NAME}"'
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
                    withCredentials([
                        string(credentialsId: 'hetzner-host', variable: 'HETZNER_HOST'),
                        string(credentialsId: 'hetzner-user', variable: 'HETZNER_USER'),
                        string(credentialsId: 'hetzner-ssh-port', variable: 'HETZNER_SSH_PORT'),
                        string(credentialsId: 'openalgo-env', variable: 'OPENALGO_ENV')
                    ]) {
                        sh '''
                            set -eu
                            SSH_OPTS="-p ${HETZNER_SSH_PORT} -o StrictHostKeyChecking=accept-new -o ConnectTimeout=15"
                            TARGET="${HETZNER_USER}@${HETZNER_HOST}"
                            COMMIT="$(git rev-parse --short=12 HEAD)"
                            RELEASE="${DEPLOY_ROOT}/releases/${BUILD_NUMBER}-${COMMIT}"

                            ssh ${SSH_OPTS} "${TARGET}" "mkdir -p '${RELEASE}' '${DEPLOY_ROOT}/releases' '${DEPLOY_ROOT}/data/db' '${DEPLOY_ROOT}/data/log' '${DEPLOY_ROOT}/data/strategies' '${DEPLOY_ROOT}/data/tmp' '${CERTBOT_WEBROOT}/.well-known/acme-challenge'"

                            tar --exclude='.git' --exclude='.env' --exclude='db/*' --exclude='log/*' --exclude='tmp/*' -czf - . \\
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
DOMAIN='${OPENALGO_DOMAIN}'
WEBROOT='${CERTBOT_WEBROOT}'
NGINX_CONFIG='${NGINX_CONFIG}'
COMMIT='${COMMIT}'

cd "\$RELEASE"

# Install only missing host dependencies. Existing Nginx sites are preserved.
if ! command -v docker >/dev/null 2>&1; then curl -fsSL https://get.docker.com | sh; fi
if ! command -v nginx >/dev/null 2>&1; then apt-get update -y && apt-get install -y nginx; fi
if ! command -v certbot >/dev/null 2>&1; then apt-get update -y && apt-get install -y certbot; fi

# Preserve OpenAlgo's persistent secrets/config after first deployment.
if [ ! -f "\${DEPLOY_ROOT}/.env" ]; then
    printf '%s\\n' '${OPENALGO_ENV}' > "\${DEPLOY_ROOT}/.env"
fi
chmod 600 "\${DEPLOY_ROOT}/.env"

set_env() {
    key="$1"; value="$2"; file="\${DEPLOY_ROOT}/.env"
    if grep -qE "^\${key}[[:space:]]*=" "\${file}"; then
        sed -i -E "s|^\${key}[[:space:]]*=.*$|\${key}='\${value}'|" "\${file}"
    else
        printf '%s=%s\\n' "\${key}" "'\${value}'" >> "\${file}"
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

# Build and replace only our own OpenAlgo container.
docker build --pull --tag "\${IMAGE_NAME}:\${COMMIT}" --tag "\${IMAGE_NAME}:current" .
docker rm -f "\${CONTAINER_NAME}" 2>/dev/null || true

if ss -lnt 2>/dev/null | grep -Eq ":(\${APP_PORT}|\${WS_PORT})[[:space:]]"; then
    echo "ERROR: dedicated OpenAlgo ports \${APP_PORT}/\${WS_PORT} are occupied."
    ss -lntp 2>/dev/null || true
    exit 1
fi

chown -R 1000:1000 "\${DEPLOY_ROOT}/data"
docker run -d \\
  --name "\${CONTAINER_NAME}" \\
  --restart unless-stopped \\
  --shm-size=2g \\
  --env-file "\${DEPLOY_ROOT}/.env" \\
  -e FLASK_HOST_IP=0.0.0.0 \\
  -e FLASK_PORT=\${INTERNAL_APP_PORT} \\
  -e WEBSOCKET_HOST=0.0.0.0 \\
  -e WEBSOCKET_PORT=\${INTERNAL_WS_PORT} \\
  -p 127.0.0.1:\${APP_PORT}:\${INTERNAL_APP_PORT} \\
  -p 127.0.0.1:\${WS_PORT}:\${INTERNAL_WS_PORT} \\
  -v "\${DEPLOY_ROOT}/.env:/app/.env" \\
  -v "\${DEPLOY_ROOT}/data/db:/app/db" \\
  -v "\${DEPLOY_ROOT}/data/log:/app/log" \\
  -v "\${DEPLOY_ROOT}/data/strategies:/app/strategies" \\
  -v "\${DEPLOY_ROOT}/data/tmp:/app/tmp" \\
  "\${IMAGE_NAME}:\${COMMIT}"

for i in \$(seq 1 60); do
    if curl -fsS --max-time 3 "http://127.0.0.1:\${APP_PORT}/health" >/dev/null 2>&1 || curl -fsS --max-time 3 "http://127.0.0.1:\${APP_PORT}/auth/check-setup" >/dev/null 2>&1; then
        echo 'OpenAlgo local health check passed.'
        break
    fi
    if [ "\$i" -eq 60 ]; then docker logs --tail 200 "\${CONTAINER_NAME}" || true; exit 1; fi
    sleep 2
done

# This exact hostname must win over the existing default Nginx vhost (the site shown as 'tapo').
# First expose only the ACME challenge path on HTTP.
cat > "\${NGINX_CONFIG}.tmp" <<NGINX_HTTP
server {
    listen 80;
    server_name \${DOMAIN};
    location ^~ /.well-known/acme-challenge/ {
        root \${WEBROOT};
        default_type text/plain;
        try_files \$uri =404;
    }
    location / { return 404; }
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

# Exact hostname, HTTPS, REST/UI, Socket.IO and the documented /ws WebSocket endpoint.
cat > "\${NGINX_CONFIG}.final" <<NGINX_FINAL
upstream openalgo_flask { server 127.0.0.1:\${APP_PORT}; keepalive 64; }
upstream openalgo_websocket { server 127.0.0.1:\${WS_PORT}; keepalive 64; }

server {
    listen 80;
    server_name \${DOMAIN};
    location ^~ /.well-known/acme-challenge/ { root \${WEBROOT}; try_files \$uri =404; }
    location / { return 301 https://\$host\$request_uri; }
}

server {
    listen 443 ssl http2;
    server_name \${DOMAIN};
    ssl_certificate \${CERT};
    ssl_certificate_key \${KEY};
    ssl_protocols TLSv1.2 TLSv1.3;
    client_max_body_size 50M;
    add_header Strict-Transport-Security "max-age=31536000" always;
    add_header X-Content-Type-Options nosniff always;
    add_header X-Frame-Options SAMEORIGIN always;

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

# Verify the exact vhost locally before reporting success.
curl -fsS --resolve "\${DOMAIN}:443:127.0.0.1" "https://\${DOMAIN}/health" >/dev/null || curl -fsS --resolve "\${DOMAIN}:443:127.0.0.1" "https://\${DOMAIN}/auth/check-setup" >/dev/null

echo "HTTPS OpenAlgo deployment passed: https://\${DOMAIN}/"
echo "WebSocket: wss://\${DOMAIN}/ws"
ln -sfn "\${RELEASE}" "\${DEPLOY_ROOT}/current"
find "\${DEPLOY_ROOT}/releases" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %p\\n' | sort -nr | tail -n +6 | cut -d' ' -f2- | xargs -r rm -rf
docker image prune -f >/dev/null 2>&1 || true
REMOTE
                        '''
                    }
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
