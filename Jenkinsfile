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
        PUBLIC_DOMAIN = 'openalgo.178.104.165.237.nip.io'
    }

    stages {
        stage('Checkout') {
            steps {
                checkout scm
                sh '''
                    set -eu
                    git status --short
                    echo "Build: ${BUILD_TAG}"
                    echo "Commit: $(git rev-parse HEAD)"
                    echo "Branch: ${BRANCH_NAME}"
                    if [ -n "${CHANGE_ID:-}" ]; then echo "Pull Request: ${CHANGE_ID}"; fi
                '''
            }
        }

        stage('Validate') {
            steps {
                sh '''
                    set -eu
                    test -f Dockerfile
                    test -f start.sh
                    test -f .sample.env
                    echo "OpenAlgo Docker deployment files validated."
                '''
            }
        }

        stage('PR Build Validation') {
            when { expression { return env.CHANGE_ID != null && env.CHANGE_ID != '' } }
            steps {
                sh '''
                    set -eu
                    echo "PR ${CHANGE_ID} validation passed."
                    echo "Production deployment is intentionally skipped for PR builds."
                '''
            }
        }

        stage('Build Production Image') {
            when {
                expression {
                    return env.BRANCH_NAME == 'main' && (!env.CHANGE_ID || env.CHANGE_ID == '')
                }
            }
            steps {
                sh '''
                    set -eu
                    echo "Production Docker build will run on Hetzner during deployment."
                '''
            }
        }

        stage('Deploy to Hetzner') {
            when {
                expression {
                    return env.BRANCH_NAME == 'main' && (!env.CHANGE_ID || env.CHANGE_ID == '')
                }
            }
            steps {
                withCredentials([
                    string(credentialsId: 'hetzner-host', variable: 'HETZNER_HOST'),
                    string(credentialsId: 'hetzner-user', variable: 'HETZNER_USER'),
                    string(credentialsId: 'hetzner-ssh-port', variable: 'HETZNER_SSH_PORT'),
                    string(credentialsId: 'openalgo-env', variable: 'OPENALGO_ENV')
                ]) {
                    sshagent(credentials: ['hetzner-ssh-key']) {
                        sh '''
                            set -eu

                            SSH_OPTS="-p ${HETZNER_SSH_PORT} -o StrictHostKeyChecking=accept-new -o ConnectTimeout=15"
                            TARGET="${HETZNER_USER}@${HETZNER_HOST}"
                            COMMIT="$(git rev-parse --short=12 HEAD)"
                            RELEASE="${DEPLOY_ROOT}/releases/${BUILD_NUMBER}-${COMMIT}"

                            echo "==> Preparing ${TARGET}:${RELEASE}"
                            ssh ${SSH_OPTS} "${TARGET}" "mkdir -p '${DEPLOY_ROOT}/releases' '${DEPLOY_ROOT}/data/db' '${DEPLOY_ROOT}/data/log' '${DEPLOY_ROOT}/data/strategies' '${DEPLOY_ROOT}/data/tmp'"

                            echo "==> Uploading source"
                            tar \\
                                --exclude='.git' \\
                                --exclude='.env' \\
                                --exclude='db/*' \\
                                --exclude='log/*' \\
                                --exclude='tmp/*' \\
                                --exclude='strategies/scripts/*' \\
                                -czf - . \\
                                | ssh ${SSH_OPTS} "${TARGET}" "mkdir -p '${RELEASE}' && tar -xzf - -C '${RELEASE}'"

                            echo "==> Installing runtime environment securely"
                            printf '%s' "${OPENALGO_ENV}" \\
                                | base64 | tr -d '\\n' \\
                                | ssh ${SSH_OPTS} "${TARGET}" "base64 -d > '${DEPLOY_ROOT}/.env' && chmod 600 '${DEPLOY_ROOT}/.env'"

                            ssh ${SSH_OPTS} "${TARGET}" "bash -s" <<REMOTE_SCRIPT
set -eu

RELEASE='${RELEASE}'
DEPLOY_ROOT='${DEPLOY_ROOT}'
IMAGE_NAME='${IMAGE_NAME}'
CONTAINER_NAME='${CONTAINER_NAME}'
APP_PORT='${APP_PORT}'
WS_PORT='${WS_PORT}'
INTERNAL_APP_PORT='${INTERNAL_APP_PORT}'
INTERNAL_WS_PORT='${INTERNAL_WS_PORT}'
PUBLIC_DOMAIN='${PUBLIC_DOMAIN}'
COMMIT='${COMMIT}'

if [ "\$(id -u)" -eq 0 ]; then
    SUDO=""
else
    SUDO="sudo"
fi

cd "\$RELEASE"

echo "==> Building OpenAlgo image"
docker build --pull --tag "\${IMAGE_NAME}:\${COMMIT}" --tag "\${IMAGE_NAME}:current" .

echo "==> Preparing persistent storage"
mkdir -p "\${DEPLOY_ROOT}/data/db" "\${DEPLOY_ROOT}/data/log" "\${DEPLOY_ROOT}/data/strategies" "\${DEPLOY_ROOT}/data/tmp"
\${SUDO} chown -R 1000:1000 "\${DEPLOY_ROOT}/data"

# Configure the public URL inside OpenAlgo without printing secrets.
\${SUDO} sed -i "s|^HOST_SERVER *=.*|HOST_SERVER = 'https://\${PUBLIC_DOMAIN}'|" "\${DEPLOY_ROOT}/.env" || true
\${SUDO} sed -i "s|^WEBSOCKET_URL *=.*|WEBSOCKET_URL='wss://\${PUBLIC_DOMAIN}/ws'|" "\${DEPLOY_ROOT}/.env" || true
\${SUDO} sed -i "s|^TRUST_PROXY_HEADERS *=.*|TRUST_PROXY_HEADERS = 'TRUE'|" "\${DEPLOY_ROOT}/.env" || true

# Keep the application private on the host. Nginx is the only public entrypoint.
docker rm -f "\${CONTAINER_NAME}" 2>/dev/null || true

docker run -d \\
    --name "\${CONTAINER_NAME}" \\
    --restart unless-stopped \\
    --shm-size=2g \\
    --env-file "\${DEPLOY_ROOT}/.env" \\
    -e PORT=\${INTERNAL_APP_PORT} \\
    -e FLASK_HOST_IP=0.0.0.0 \\
    -e WEBSOCKET_HOST=0.0.0.0 \\
    -p 127.0.0.1:\${APP_PORT}:\${INTERNAL_APP_PORT} \\
    -p 127.0.0.1:\${WS_PORT}:\${INTERNAL_WS_PORT} \\
    -v "\${DEPLOY_ROOT}/.env:/app/.env" \\
    -v "\${DEPLOY_ROOT}/data/db:/app/db" \\
    -v "\${DEPLOY_ROOT}/data/log:/app/log" \\
    -v "\${DEPLOY_ROOT}/data/strategies:/app/strategies" \\
    -v "\${DEPLOY_ROOT}/data/tmp:/app/tmp" \\
    "\${IMAGE_NAME}:\${COMMIT}"

# Wait for the application before configuring the public proxy.
for i in \$(seq 1 30); do
    if curl -fsS --max-time 3 "http://127.0.0.1:\${APP_PORT}/" >/dev/null 2>&1; then
        echo "OpenAlgo application health check passed."
        break
    fi
    if [ "\$i" -eq 30 ]; then
        docker logs --tail 150 "\${CONTAINER_NAME}" || true
        exit 1
    fi
    sleep 2
done

# Install nginx/certbot if this is the first deployment. Existing installations are reused.
if ! command -v nginx >/dev/null 2>&1; then
    \${SUDO} apt-get update -y
    \${SUDO} DEBIAN_FRONTEND=noninteractive apt-get install -y nginx
fi

if ! command -v certbot >/dev/null 2>&1; then
    \${SUDO} apt-get update -y
    \${SUDO} DEBIAN_FRONTEND=noninteractive apt-get install -y certbot
fi

NGINX_CONF="/etc/nginx/conf.d/openalgo.conf"
CERT_DIR="/etc/letsencrypt/live/\${PUBLIC_DOMAIN}"
WEBROOT="/var/www/certbot"
\${SUDO} mkdir -p "\${WEBROOT}"

# Temporary HTTP-only vhost so Let's Encrypt can validate the nip.io hostname.
\${SUDO} tee "\${NGINX_CONF}" >/dev/null <<NGINX_HTTP
server {
    listen 80;
    listen [::]:80;
    server_name \${PUBLIC_DOMAIN};

    location /.well-known/acme-challenge/ {
        root \${WEBROOT};
    }

    location / {
        proxy_pass http://127.0.0.1:\${APP_PORT};
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }
}
NGINX_HTTP

\${SUDO} nginx -t
\${SUDO} systemctl enable nginx
\${SUDO} systemctl reload nginx

# Obtain a public certificate when one does not already exist.
if [ ! -s "\${CERT_DIR}/fullchain.pem" ] || [ ! -s "\${CERT_DIR}/privkey.pem" ]; then
    \${SUDO} certbot certonly --webroot -w "\${WEBROOT}" -d "\${PUBLIC_DOMAIN}" \\
        --non-interactive --agree-tos --register-unsafely-without-email
fi

if [ ! -s "\${CERT_DIR}/fullchain.pem" ] || [ ! -s "\${CERT_DIR}/privkey.pem" ]; then
    echo "TLS certificate was not created; refusing to publish an insecure HTTPS endpoint."
    exit 1
fi

# Final HTTPS reverse proxy. OpenAlgo REST/UI uses :5001; its public WebSocket is /ws -> :8766.
\${SUDO} tee "\${NGINX_CONF}" >/dev/null <<NGINX_HTTPS
server {
    listen 80;
    listen [::]:80;
    server_name \${PUBLIC_DOMAIN};

    location /.well-known/acme-challenge/ {
        root \${WEBROOT};
    }

    location / {
        return 301 https://\$host\$request_uri;
    }
}

server {
    listen 443 ssl;
    listen [::]:443 ssl;
    server_name \${PUBLIC_DOMAIN};

    ssl_certificate \${CERT_DIR}/fullchain.pem;
    ssl_certificate_key \${CERT_DIR}/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;

    client_max_body_size 50M;

    add_header Strict-Transport-Security "max-age=31536000" always;
    add_header X-Content-Type-Options nosniff always;
    add_header X-Frame-Options SAMEORIGIN always;

    location = /ws {
        proxy_pass http://127.0.0.1:\${WS_PORT};
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto https;
        proxy_read_timeout 86400s;
        proxy_send_timeout 86400s;
        proxy_buffering off;
    }

    location /ws/ {
        proxy_pass http://127.0.0.1:\${WS_PORT}/;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto https;
        proxy_read_timeout 86400s;
        proxy_send_timeout 86400s;
        proxy_buffering off;
    }

    location /socket.io/ {
        proxy_pass http://127.0.0.1:\${APP_PORT}/socket.io/;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto https;
        proxy_read_timeout 86400s;
        proxy_send_timeout 86400s;
        proxy_buffering off;
    }

    location / {
        proxy_pass http://127.0.0.1:\${APP_PORT};
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto https;
        proxy_read_timeout 300s;
        proxy_send_timeout 300s;
    }
}
NGINX_HTTPS

\${SUDO} nginx -t
\${SUDO} systemctl reload nginx

# Local HTTPS validation using the actual certificate and hostname.
curl -fsS --resolve "\${PUBLIC_DOMAIN}:443:127.0.0.1" "https://\${PUBLIC_DOMAIN}/" >/dev/null

ln -sfn "\${RELEASE}" "\${DEPLOY_ROOT}/current"
find "\${DEPLOY_ROOT}/releases" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %p\\n' | sort -nr | tail -n +6 | cut -d' ' -f2- | xargs -r rm -rf
docker image prune -f >/dev/null 2>&1 || true

echo "Production deployment complete: \${COMMIT}"
echo "OpenAlgo HTTPS: https://\${PUBLIC_DOMAIN}/"
echo "OpenAlgo REST API: https://\${PUBLIC_DOMAIN}/api/v1"
echo "OpenAlgo WebSocket: wss://\${PUBLIC_DOMAIN}/ws"
echo "Internal HTTP: 127.0.0.1:\${APP_PORT}"
echo "Internal WebSocket: 127.0.0.1:\${WS_PORT}"
REMOTE_SCRIPT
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
                    echo "PR ${env.CHANGE_ID} validated successfully. Production was NOT deployed."
                } else if (env.BRANCH_NAME == 'main') {
                    echo "OpenAlgo production deployment completed. HTTPS: https://${env.PUBLIC_DOMAIN}/"
                } else {
                    echo "Branch ${env.BRANCH_NAME} validated; no production deployment."
                }
            }
        }
        failure {
            echo 'OpenAlgo CI/CD failed. Check the Jenkins console output.'
        }
    }
}
