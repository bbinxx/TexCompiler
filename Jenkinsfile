// Jenkinsfile — clone the repository and deploy TexCompiler with Docker Compose.
//
// Deploy target: 127.0.0.1:8001, per deploy/texcompiler.env.example
//   TEXCOMPILER_BIND=127.0.0.1:8001
// and compose.yaml
//   ports: "127.0.0.1:${TEXCOMPILER_PORT:-8001}:8000"
// The container listens on PORT=8000 (Dockerfile) and is mapped to 8001 on the host.
//
// The native (non-Docker) path is ./run.sh -> scripts/dev/run-rust.sh; this
// pipeline deliberately uses the Docker path so the service runs in the
// hardened compose.yaml profile (read-only rootfs, cap_drop ALL, seccomp,
// pids/memory/cpu limits) instead of directly on the executor.
//
// Rust gates (fmt, clippy, test, release build) do run natively on the
// executor before the image build, matching .github/workflows/rust.yml.
pipeline {
    agent any                               // executor must have Docker + Compose

    options {
        timestamps()
        disableConcurrentBuilds()
        timeout(time: 60, unit: 'MINUTES')  // cargo release build + first TeX Live image build
        buildDiscarder(logRotator(numToKeepStr: '20'))
    }

    environment {
        COMPOSE_PROJECT_NAME    = 'texcompiler'
        TEXCOMPILER_PORT        = '8001'           // host port; matches TEXCOMPILER_BIND
        TEXCOMPILER_TEX_PROFILE = 'compatible'     // Dockerfile ARG TEX_PROFILE: compatible | full
        RUST_LOG                = 'info'           // deploy/texcompiler.env.example
        SERVICE_URL             = 'http://127.0.0.1:8001'
        // Optional. Leave unset for unauthenticated compilation; compose.yaml
        // passes ${TEXCOMPILER_API_TOKEN:-} into the container. To use one:
        //   TEXCOMPILER_API_TOKEN = credentials('texcompiler-api-token')
    }

    stages {
        stage('Clone') {
            steps {
                checkout scm                // job must be configured as "Pipeline script from SCM"
                // otherwise, explicit clone:
                // git branch: 'dev', url: 'https://github.com/bbinxx/TexCompiler.git'
            }
        }

        stage('Preflight') {
            steps {
                sh '''
                    set -euo pipefail
                    command -v docker >/dev/null || { echo 'docker is not installed on this executor'; exit 1; }
                    docker version --format 'Docker server {{.Server.Version}}'
                    docker compose version
                    command -v rustup >/dev/null || {
                      echo 'rustup is not installed on this executor; install it and toolchain 1.100.0'
                      exit 1
                    }
                    test -f Dockerfile
                    test -f compose.yaml
                    test -f deploy/seccomp.json
                '''
            }
        }

        stage('Rust gates') {
            steps {
                // Mirrors .github/workflows/rust.yml against rust-toolchain.toml
                // (channel 1.100.0, components rustfmt + clippy).
                sh '''
                    set -euo pipefail
                    if ! rustup toolchain list | grep -q '^1.100.0'; then
                      rustup toolchain install 1.100.0 --profile minimal --component rustfmt --component clippy
                    fi
                    cargo +1.100.0 fmt --all -- --check
                    cargo +1.100.0 clippy --locked --all-targets --all-features -- -D warnings
                    cargo +1.100.0 test --locked --all-features
                    cargo +1.100.0 build --locked --release
                    if command -v node >/dev/null 2>&1; then
                      node --test tests/web/*.test.mjs
                    else
                      echo 'node not found on this executor; skipping node --test tests/web/*.test.mjs'
                    fi
                '''
            }
        }

        stage('Build') {
            steps {
                // TEXCOMPILER_TEX_PROFILE becomes Dockerfile ARG TEX_PROFILE.
                sh 'docker compose build'
            }
        }

        stage('Container policy check') {
            steps {
                sh '''
                    set -euo pipefail
                    if command -v node >/dev/null 2>&1 && test -r /proc/sys/user/max_user_namespaces; then
                      node scripts/verification/container-policy.cjs
                    else
                      echo 'Skipping scripts/verification/container-policy.cjs (node or namespace sysctl unavailable).'
                    fi
                '''
            }
        }

        stage('Deploy') {
            steps {
                sh '''
                    set -euo pipefail
                    docker compose up -d
                '''
            }
        }

        stage('Verify') {
            steps {
                // Dockerfile HEALTHCHECK has start-period=90s, so poll /ready
                // rather than relying on a single immediate request.
                sh '''
                    set -euo pipefail
                    echo "Waiting for $SERVICE_URL/ready"
                    ready=0
                    for attempt in $(seq 1 60); do
                      if curl -fsS --max-time 5 "$SERVICE_URL/ready" >/dev/null 2>&1; then
                        ready=1
                        break
                      fi
                      sleep 3
                    done
                    if [ "$ready" -ne 1 ]; then
                      echo 'TexCompiler /ready health check failed.'
                      exit 1
                    fi
                    curl -fsS "$SERVICE_URL/ready"; echo
                    docker compose ps
                '''
            }
        }
    }

    post {
        success {
            echo "TexCompiler deployed at ${env.SERVICE_URL} (port ${env.TEXCOMPILER_PORT})."
        }
        failure {
            // Runs after early aborts too, when the pipeline may already have
            // left the node block; tolerate a missing node/FilePath context.
            script {
                try {
                    sh 'docker compose ps; docker compose logs --tail 200 texcompiler'
                } catch (diagnosticsError) {
                    echo "Diagnostics skipped: ${diagnosticsError.message}"
                }
            }
        }
    }
}
