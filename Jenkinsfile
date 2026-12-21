// Jenkinsfile — clone the repository and deploy TexCompiler with Docker Compose.
//
// Deploy target: 127.0.0.1:8001, per deploy/texcompiler.env.example
//   TEXCOMPILER_BIND=127.0.0.1:8001
// and compose.yaml
//   ports: "127.0.0.1:${TEXCOMPILER_PORT:-8001}:8000"
// The container listens on PORT=8000 (Dockerfile) and is mapped to 8001 on the host.
//
// The executor needs only Docker + the Compose plugin: the Rust gates run
// inside the same pinned rust:1.100.0-bookworm image the Dockerfile builds
// with, so no rustup, system toolchain or Node install is required on the
// Jenkins node. The native (non-Docker) path is ./run.sh ->
// scripts/dev/run-rust.sh; this pipeline deploys through compose.yaml so the
// service runs in the hardened profile (read-only rootfs, cap_drop ALL,
// seccomp, pids/memory/cpu limits) instead of directly on the executor.
//
// Every sh step below must stay POSIX: Jenkins executes them with /bin/sh,
// which is dash on Debian/Ubuntu agents, so bashisms (pipefail, [[ ]],
// arrays) fail before the stage starts. The one bash -c lives inside the
// Rust container, where bash exists.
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
        // Same digest the Dockerfile builds with, so gates and image agree.
        RUST_IMAGE              = 'rust:1.100.0-bookworm@sha256:ade39a710ef85f3506cffcfec3e8a24ba090badef1dff2fb798f71d878833fea'
        NODE_IMAGE              = 'node:22-alpine'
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
                    set -eu
                    command -v docker >/dev/null || { echo 'docker is not installed on this executor'; exit 1; }
                    docker version --format 'Docker server {{.Server.Version}}'
                    docker compose version
                    # Host namespace policy. GitHub's workflows relax this before
                    # running container-policy.cjs (.github/workflows/container.yml),
                    # and the deployed service's bwrap sandbox needs it too: with the
                    # restriction on, bwrap dies at loopback setup ("Failed
                    # RTM_NEWADDR") and readiness fails closed. Print it every run and
                    # shout when it is the known blocker.
                    echo "userns limit: $(cat /proc/sys/user/max_user_namespaces 2>/dev/null || echo unknown)"
                    restrict="$(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2>/dev/null || echo absent)"
                    echo "apparmor_restrict_unprivileged_userns: $restrict"
                    if [ "$restrict" = "1" ]; then
                      echo 'WARNING: kernel.apparmor_restrict_unprivileged_userns=1 blocks the unprivileged user namespaces bwrap needs.'
                      echo 'WARNING: expected failures: Container policy check, deployed /ready (service unusable on 127.0.0.1:8001).'
                      echo 'WARNING: host fix, run as root: sysctl -w kernel.apparmor_restrict_unprivileged_userns=0 (persist in /etc/sysctl.d/).'
                    fi
                    test -f Dockerfile
                    test -f compose.yaml
                    test -f deploy/seccomp.json
                    test -f rust-toolchain.toml
                '''
            }
        }

        stage('Rust gates') {
            steps {
                // Mirrors .github/workflows/rust.yml, but executes inside the
                // pinned Rust image so the executor needs no toolchain.
                // CARGO_TARGET_DIR points at /tmp so the container never writes
                // root-owned files into the Jenkins workspace.
                sh '''
                    set -eu
                    mkdir -p "$HOME/.cache/texcompiler-cargo-registry"
                    docker run --rm \
                      -v "$WORKSPACE:/src" \
                      -v "$HOME/.cache/texcompiler-cargo-registry:/usr/local/cargo/registry" \
                      -w /src \
                      -e CARGO_TARGET_DIR=/tmp/texcompiler-target \
                      "$RUST_IMAGE" \
                      bash -euo pipefail -c "
                        cargo fmt --version >/dev/null 2>&1 || rustup component add rustfmt clippy
                        echo '--- cargo fmt ---'
                        cargo fmt --all -- --check
                        echo '--- cargo clippy ---'
                        cargo clippy --locked --all-targets --all-features -- -D warnings
                        echo '--- cargo test ---'
                        cargo test --locked --all-features
                        echo '--- cargo build --release ---'
                        cargo build --locked --release
                        echo '--- rust gates passed ---'
                      "
                '''
            }
        }

        stage('Web tests') {
            steps {
                // Always containerized: web/static/js/project.js is ESM without
                // a package.json, so only Node >= 22 auto-detects it. The agent
                // ships Node 18, which fails with "Named export not found"
                // (reproduced: node18 exit=1, node22 pass 3 fail 0).
                // scripts/verification/browser.cjs is the Chrome-based check and
                // is intentionally not run here.
                sh '''
                    set -eu
                    docker run --rm -v "$WORKSPACE:/src" -w /src "$NODE_IMAGE" \
                      node --test tests/web/*.test.mjs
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
                // scripts/verification/container-policy.cjs is tuned for GitHub's
                // disposable runner, which first relaxes
                // kernel.apparmor_restrict_unprivileged_userns
                // (.github/workflows/container.yml:22-26). On an agent with
                // different namespace policy its negative control fails at bwrap
                // loopback setup ("Failed RTM_NEWADDR") instead of the expected
                // read-only write. Report host policy and continue as UNSTABLE
                // rather than block the deploy: the gate is visibly not passed.
                catchError(buildResult: 'UNSTABLE', stageResult: 'FAILURE') {
                    sh '''
                        set -eu
                        if command -v node >/dev/null 2>&1 && test -r /proc/sys/user/max_user_namespaces; then
                          node scripts/verification/container-policy.cjs
                        else
                          echo 'Skipping scripts/verification/container-policy.cjs (node or namespace sysctl unavailable).'
                        fi
                    '''
                }
            }
            post {
                failure {
                    // Best-effort host diagnostics; never fails the stage.
                    sh '''
                        echo "userns limit: $(cat /proc/sys/user/max_user_namespaces 2>/dev/null || echo unknown)"
                        echo "apparmor_restrict_unprivileged_userns: $(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2>/dev/null || echo absent)"
                        docker info --format 'security options: {{.SecurityOptions}}' 2>/dev/null || echo 'docker info unavailable'
                        echo 'Host prep used by CI: sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0'
                    '''
                }
            }
        }

        stage('Deploy') {
            steps {
                // Always start a fresh container. Readiness is probed exactly once
                // at process start (src/api/routes.rs) and never re-probed, so a
                // container left over from an earlier run stays not-ready forever
                // even after the host is fixed. Compose also skips recreation when
                // the image config digest is unchanged (all layers cached), which
                // would make Verify test a stale process instead of this run's.
                sh '''
                    set -eu
                    docker compose up -d --force-recreate
                '''
            }
        }

        stage('Verify') {
            steps {
                // Dockerfile HEALTHCHECK has start-period=90s, so poll /ready
                // rather than relying on a single immediate request.
                sh '''
                    set -eu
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
