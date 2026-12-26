pipeline {
    agent any

    options {
        timestamps()
        disableConcurrentBuilds()
        timeout(time: 45, unit: 'MINUTES')
        buildDiscarder(logRotator(numToKeepStr: '15'))
    }

    parameters {
        string(
            name: 'ENV_FILE',
            defaultValue: '.env',
            description: 'Path to the .env file on the Jenkins agent (keep it outside the workspace so cleanups do not wipe it).'
        )
    }

    environment {
        COMPOSE_PROJECT_NAME = 'texcompiler'
        TEXCOMPILER_ENV_FILE = "${params.ENV_FILE}"
        RUST_IMAGE           = 'rust:1.100.0-bookworm@sha256:ade39a710ef85f3506cffcfec3e8a24ba090badef1dff2fb798f71d878833fea'
        NODE_IMAGE           = 'node:22-alpine'
    }

    stages {
        stage('Preflight') {
            steps {
                sh '''
                    set -eu
                    if [ ! -f "$TEXCOMPILER_ENV_FILE" ]; then
                      echo "Missing env file: $TEXCOMPILER_ENV_FILE"
                      exit 1
                    fi
                    if [ ! -r "$TEXCOMPILER_ENV_FILE" ]; then
                      echo "Permission denied reading env file: $TEXCOMPILER_ENV_FILE"
                      echo "Host fix: sudo chown $(id -un):$(id -gn) '$TEXCOMPILER_ENV_FILE' || sudo chmod 640 '$TEXCOMPILER_ENV_FILE'"
                      exit 1
                    fi
                    restrict="$(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2>/dev/null || echo absent)"
                    if [ "$restrict" = "1" ]; then
                      echo 'WARNING: apparmor_restrict_unprivileged_userns=1 blocks bwrap. Fix: sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0'
                    fi
                '''
            }
        }

        stage('Checks') {
            parallel {
                stage('Rust gates') {
                    steps {
                        sh '''
                            set -eu
                            mkdir -p "$HOME/.cache/texcompiler-cargo-registry" "$HOME/.cache/texcompiler-target"
                            docker run --rm \
                              -v "$WORKSPACE:/src" \
                              -v "$HOME/.cache/texcompiler-cargo-registry:/usr/local/cargo/registry" \
                              -v "$HOME/.cache/texcompiler-target:/tmp/texcompiler-target" \
                              -w /src \
                              -e CARGO_TARGET_DIR=/tmp/texcompiler-target \
                              -e CARGO_BUILD_JOBS=2 \
                              "$RUST_IMAGE" \
                              bash -euo pipefail -c "
                                cargo fmt --version >/dev/null 2>&1 || rustup component add rustfmt clippy
                                cargo fmt --all -- --check
                                cargo clippy --locked --all-targets --all-features -- -D warnings
                                cargo test --locked --all-features
                              "
                        '''
                    }
                }

                stage('Web tests') {
                    steps {
                        sh '''
                            set -eu
                            docker run --rm -v "$WORKSPACE:/src" -w /src "$NODE_IMAGE" \
                              node --test tests/web/*.test.mjs
                        '''
                    }
                }
            }
        }

        stage('Build & Deploy') {
            steps {
                sh 'docker compose --env-file "$TEXCOMPILER_ENV_FILE" up -d --build --force-recreate'
            }
        }

        stage('Container policy check') {
            steps {
                catchError(buildResult: 'UNSTABLE', stageResult: 'FAILURE') {
                    sh '''
                        set -eu
                        if command -v node >/dev/null 2>&1 && test -r /proc/sys/user/max_user_namespaces; then
                          node scripts/verification/container-policy.cjs
                        else
                          echo 'Skipping container-policy.cjs (node or namespace sysctl unavailable).'
                        fi
                    '''
                }
            }
        }

        stage('Verify') {
            steps {
                sh '''
                    set -eu
                    PORT_VALUE="$(grep -E '^TEXCOMPILER_PORT=' "$TEXCOMPILER_ENV_FILE" | cut -d= -f2-)"
                    test -n "$PORT_VALUE" || { echo "TEXCOMPILER_PORT is missing in $TEXCOMPILER_ENV_FILE"; exit 1; }
                    SERVICE_URL="http://127.0.0.1:${PORT_VALUE}"
                    for attempt in $(seq 1 60); do
                      if curl -fsS --max-time 5 "$SERVICE_URL/ready" >/dev/null 2>&1; then
                        curl -fsS "$SERVICE_URL/ready"; echo
                        docker compose --env-file "$TEXCOMPILER_ENV_FILE" ps
                        exit 0
                      fi
                      sleep 3
                    done
                    echo 'TexCompiler /ready health check failed.'
                    exit 1
                '''
            }
        }
    }

    post {
        failure {
            script {
                try {
                    sh 'docker compose --env-file "$TEXCOMPILER_ENV_FILE" ps; docker compose --env-file "$TEXCOMPILER_ENV_FILE" logs --tail 100 texcompiler'
                } catch (err) {
                    echo "Diagnostics skipped: ${err.message}"
                }
            }
        }
    }
}