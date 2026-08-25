pipeline {
    agent any

    options {
        timestamps()
        disableConcurrentBuilds()
        skipDefaultCheckout(true)
        buildDiscarder(logRotator(numToKeepStr: '20'))
    }

    environment {
        // Jenkins global/environment configuration
        HETZNER_HOST = credentials('hetzner-host')
        HETZNER_USER = credentials('hetzner-user')
        HETZNER_SSH_PORT = credentials('hetzner-ssh-port')

        // Remote deployment paths
        DEPLOY_ROOT = '/opt/openalgo'
        SOURCE_DIR = '/opt/openalgo/source'
        IMAGE_NAME = 'openalgo'
        CONTAINER_NAME = 'openalgo'
        HEALTH_URL = 'http://127.0.0.1:5000/'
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
                            ssh ${SSH_OPTS} "${TARGET}" "mkdir -p '${DEPLOY_ROOT}/releases' '${DEPLOY_ROOT}/data/db' '${DEPLOY_ROOT}/data/log' '${DEPLOY_ROOT}/data/strategies' '${DEPLOY_ROOT}/data/tmp' '${DEPLOY_ROOT}/source'"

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

                            echo "==> Installing runtime environment file"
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

cd "\$RELEASE"

echo "Building \${IMAGE_NAME}:\${COMMIT}"
docker build --pull --tag "\${IMAGE_NAME}:\${COMMIT}" --tag "\${IMAGE_NAME}:current" .

echo "Stopping previous container (if present)"
docker rm -f "\${CONTAINER_NAME}" 2>/dev/null || true

# Persistent application data lives outside release directories.
# The .env file is also kept outside the source tree and never committed.
mkdir -p "\${DEPLOY_ROOT}/data/db" \\
         "\${DEPLOY_ROOT}/data/log" \\
         "\${DEPLOY_ROOT}/data/strategies" \\
         "\${DEPLOY_ROOT}/data/tmp"

chown -R 1000:1000 "\${DEPLOY_ROOT}/data"

# Start in production mode. Keep host ports private to the server; put
# Nginx/Caddy/Cloudflare in front of port 5000 for public HTTPS access.
docker run -d \\
    --name "\${CONTAINER_NAME}" \\
    --restart unless-stopped \\
    --shm-size=2g \\
    --env-file "\${DEPLOY_ROOT}/.env" \\
    -e PORT=5000 \\
    -p 127.0.0.1:5000:5000 \\
    -p 127.0.0.1:8765:8765 \\
    -v "\${DEPLOY_ROOT}/.env:/app/.env" \\
    -v "\${DEPLOY_ROOT}/data/db:/app/db" \\
    -v "\${DEPLOY_ROOT}/data/log:/app/log" \\
    -v "\${DEPLOY_ROOT}/data/strategies:/app/strategies" \\
    -v "\${DEPLOY_ROOT}/data/tmp:/app/tmp" \\
    "\${IMAGE_NAME}:\${COMMIT}"

echo "Waiting for OpenAlgo..."
for i in \$(seq 1 30); do
    if curl -fsS --max-time 3 http://127.0.0.1:5000/ >/dev/null 2>&1; then
        echo "OpenAlgo health check passed."
        break
    fi
    if [ "\$i" -eq 30 ]; then
        echo "OpenAlgo failed health check. Recent logs:"
        docker logs --tail 150 "\${CONTAINER_NAME}" || true
        exit 1
    fi
    sleep 2
done

# Keep the current release pointer for diagnostics/rollback.
ln -sfn "\${RELEASE}" "\${DEPLOY_ROOT}/current"

# Remove old release directories, keeping the newest 5.
find "\${DEPLOY_ROOT}/releases" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %p\\n' \\
    | sort -nr \\
    | tail -n +6 \\
    | cut -d' ' -f2- \\
    | xargs -r rm -rf

# Remove dangling/old OpenAlgo images but retain current and the latest few.
docker image prune -f >/dev/null 2>&1 || true

echo "Deployment complete: \${COMMIT}"
REMOTE_SCRIPT
                        '''
                    }
                }
            }
        }
    }

    post {
        success {
            echo 'OpenAlgo deployment completed successfully.'
        }
        failure {
            echo 'OpenAlgo deployment failed. Check the Hetzner container logs before retrying.'
        }
    }
}
