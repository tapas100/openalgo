// CI smoke-test branch: PR builds validate only; main deploys to production.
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
            when { changeRequest() }
            steps {
                withCredentials([
                    string(credentialsId: 'hetzner-host', variable: 'HETZNER_HOST'),
                    string(credentialsId: 'hetzner-user', variable: 'HETZNER_USER'),
                    string(credentialsId: 'hetzner-ssh-port', variable: 'HETZNER_SSH_PORT')
                ]) {
                    sshagent(credentials: ['hetzner-ssh-key']) {
                        sh '''
                            set -eu

                            SSH_OPTS="-p ${HETZNER_SSH_PORT} -o StrictHostKeyChecking=accept-new -o ConnectTimeout=15"
                            TARGET="${HETZNER_USER}@${HETZNER_HOST}"
                            PR_TAG="openalgo:pr-${CHANGE_ID}-${BUILD_NUMBER}"
                            REMOTE_DIR="/tmp/openalgo-pr-${CHANGE_ID}-${BUILD_NUMBER}"

                            echo "Validating Docker build remotely on Hetzner: ${PR_TAG}"
                            ssh ${SSH_OPTS} "${TARGET}" "rm -rf '${REMOTE_DIR}' && mkdir -p '${REMOTE_DIR}'"

                            tar \\
                                --exclude='.git' \\
                                --exclude='.env' \\
                                --exclude='db/*' \\
                                --exclude='log/*' \\
                                --exclude='tmp/*' \\
                                -czf - . \\
                                | ssh ${SSH_OPTS} "${TARGET}" "tar -xzf - -C '${REMOTE_DIR}'"

                            ssh ${SSH_OPTS} "${TARGET}" "bash -s" <<REMOTE_SCRIPT
set -eu
REMOTE_DIR='${REMOTE_DIR}'
PR_TAG='${PR_TAG}'
cd "\$REMOTE_DIR"

docker build --pull --tag "\$PR_TAG" .
docker image rm "\$PR_TAG" >/dev/null 2>&1 || true
rm -rf "\$REMOTE_DIR"

echo "PR Docker build validation passed. Production was NOT deployed."
REMOTE_SCRIPT
                        '''
                    }
                }
            }
        }

        stage('Build Production Image') {
            when {
                allOf {
                    branch 'main'
                    not { changeRequest() }
                }
            }
            steps {
                sh '''
                    set -eu
                    echo "Production Docker image will be built on Hetzner during deployment."
                '''
            }
        }

        stage('Deploy to Hetzner') {
            when {
                allOf {
                    branch 'main'
                    not { changeRequest() }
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
COMMIT='${COMMIT}'

cd "\$RELEASE"
docker build --pull --tag "\${IMAGE_NAME}:\${COMMIT}" --tag "\${IMAGE_NAME}:current" .
docker rm -f "\${CONTAINER_NAME}" 2>/dev/null || true

mkdir -p "\${DEPLOY_ROOT}/data/db" "\${DEPLOY_ROOT}/data/log" "\${DEPLOY_ROOT}/data/strategies" "\${DEPLOY_ROOT}/data/tmp"
chown -R 1000:1000 "\${DEPLOY_ROOT}/data"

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

for i in \$(seq 1 30); do
    if curl -fsS --max-time 3 "http://127.0.0.1:\${APP_PORT}/" >/dev/null 2>&1; then
        echo "OpenAlgo health check passed on :\${APP_PORT}."
        break
    fi
    if [ "\$i" -eq 30 ]; then
        docker logs --tail 150 "\${CONTAINER_NAME}" || true
        exit 1
    fi
    sleep 2
done

ln -sfn "\${RELEASE}" "\${DEPLOY_ROOT}/current"
find "\${DEPLOY_ROOT}/releases" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %p\\n' | sort -nr | tail -n +6 | cut -d' ' -f2- | xargs -r rm -rf
docker image prune -f >/dev/null 2>&1 || true

echo "Production deployment complete: \${COMMIT}"
echo "OpenAlgo HTTP/API: 127.0.0.1:\${APP_PORT}"
echo "OpenAlgo WebSocket: 127.0.0.1:\${WS_PORT}"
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
                    echo 'OpenAlgo production deployment completed successfully.'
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
