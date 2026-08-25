pipeline {
    agent any

    options {
        timestamps()
        disableConcurrentBuilds()
        skipDefaultCheckout(true)
        buildDiscarder(logRotator(numToKeepStr: '20'))
    }

    environment {
        HETZNER_HOST = credentials('hetzner-host')
        HETZNER_USER = credentials('hetzner-user')
        HETZNER_SSH_PORT = credentials('hetzner-ssh-port')

        // Dedicated OpenAlgo deployment namespace on the shared Hetzner host.
        // Regenerative Estate uses 8090; OpenAlgo uses 5001/8766 on the host.
        DEPLOY_ROOT = '/opt/openalgo'
        IMAGE_NAME = 'openalgo'
        CONTAINER_NAME = 'openalgo'
        APP_PORT = '5001'
        WS_PORT = '8766'
        INTERNAL_APP_PORT = '5000'
        INTERNAL_WS_PORT = '8765'
    }

    stages {
        stage('Checkout') {
            steps {
                checkout scm
                sh '''
                    set -eu
                    git status --short
                    echo "Deploying commit: $(git rev-parse HEAD)"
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

        stage('Deploy to Hetzner') {
            steps {
                sshagent(credentials: ['hetzner-ssh-key']) {
                    withCredentials([
                        string(credentialsId: 'openalgo-env', variable: 'OPENALGO_ENV')
                    ]) {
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
                                | ssh ${SSH_OPTS} "${TARGET}" "base64 -d > '${DEPLOY_ROOT}/.env' && chown 1000:1000 '${DEPLOY_ROOT}/.env' && chmod 600 '${DEPLOY_ROOT}/.env'"

                            echo "==> Building Docker image on Hetzner"
                            ssh ${SSH_OPTS} "${TARGET}" "bash -s" <<REMOTE_SCRIPT
set -eu

RELEASE='${RELEASE}'
DEPLOY_ROOT='${DEPLOY_ROOT}'
IMAGE_NAME='${IMAGE_NAME}'
CONTAINER_NAME='${CONTAINER_NAME}'
COMMIT='${COMMIT}'
APP_PORT='${APP_PORT}'
WS_PORT='${WS_PORT}'
INTERNAL_APP_PORT='${INTERNAL_APP_PORT}'
INTERNAL_WS_PORT='${INTERNAL_WS_PORT}'

cd "\$RELEASE"

echo "Building \${IMAGE_NAME}:\${COMMIT}"
docker build --pull --tag "\${IMAGE_NAME}:\${COMMIT}" --tag "\${IMAGE_NAME}:current" .

# Do not disturb other services on this shared Hetzner host.
docker rm -f "\${CONTAINER_NAME}" 2>/dev/null || true

mkdir -p "\${DEPLOY_ROOT}/data/db" \\
         "\${DEPLOY_ROOT}/data/log" \\
         "\${DEPLOY_ROOT}/data/strategies" \\
         "\${DEPLOY_ROOT}/data/tmp"

chown -R 1000:1000 "\${DEPLOY_ROOT}/data"

# OpenAlgo's application still listens on its normal internal container ports.
# Only the HOST ports are changed to avoid collisions:
#   OpenAlgo HTTP/API -> 127.0.0.1:5001
#   OpenAlgo WebSocket -> 127.0.0.1:8766
# Regenerative Estate remains on 127.0.0.1:8090.
docker run -d \\
    --name "\${CONTAINER_NAME}" \\
    --restart unless-stopped \\
    --shm-size=2g \\
    --env-file "\${DEPLOY_ROOT}/.env" \\
    -e PORT=\${INTERNAL_APP_PORT} \\
    -p 127.0.0.1:\${APP_PORT}:\${INTERNAL_APP_PORT} \\
    -p 127.0.0.1:\${WS_PORT}:\${INTERNAL_WS_PORT} \\
    -v "\${DEPLOY_ROOT}/.env:/app/.env" \\
    -v "\${DEPLOY_ROOT}/data/db:/app/db" \\
    -v "\${DEPLOY_ROOT}/data/log:/app/log" \\
    -v "\${DEPLOY_ROOT}/data/strategies:/app/strategies" \\
    -v "\${DEPLOY_ROOT}/data/tmp:/app/tmp" \\
    "\${IMAGE_NAME}:\${COMMIT}"

echo "Waiting for OpenAlgo on host port \${APP_PORT}..."
for i in \$(seq 1 30); do
    if curl -fsS --max-time 3 "http://127.0.0.1:\${APP_PORT}/" >/dev/null 2>&1; then
        echo "OpenAlgo health check passed on :\${APP_PORT}."
        break
    fi
    if [ "\$i" -eq 30 ]; then
        echo "OpenAlgo failed health check. Recent logs:"
        docker logs --tail 150 "\${CONTAINER_NAME}" || true
        exit 1
    fi
    sleep 2
done

ln -sfn "\${RELEASE}" "\${DEPLOY_ROOT}/current"

# Keep the newest five source releases.
find "\${DEPLOY_ROOT}/releases" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %p\\n' \\
    | sort -nr \\
    | tail -n +6 \\
    | cut -d' ' -f2- \\
    | xargs -r rm -rf

docker image prune -f >/dev/null 2>&1 || true

echo "OpenAlgo deployment complete: \${COMMIT}"
echo "HTTP/API: 127.0.0.1:\${APP_PORT}"
echo "WebSocket: 127.0.0.1:\${WS_PORT}"
REMOTE_SCRIPT
                        '''
                    }
                }
            }
        }
    }

    post {
        success {
            echo 'OpenAlgo deployment completed successfully on dedicated host ports 5001/8766.'
        }
        failure {
            echo 'OpenAlgo deployment failed. Check the Jenkins console and Hetzner container logs.'
        }
    }
}
