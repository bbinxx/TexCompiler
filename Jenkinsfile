pipeline {
    agent { label 'atlas-docker' }

    options {
        disableConcurrentBuilds()
        skipDefaultCheckout(true)
        timestamps()
        timeout(time: 45, unit: 'MINUTES')
    }

    // The job loads this Jenkinsfile from dev, but deploys only main.
    // Cron polling is intentional: it checks main without requiring Jenkins
    // to be reachable from GitHub or exposing a webhook endpoint.
    triggers {
        cron('H/3 * * * *')
    }

    environment {
        ATLAS_COMPOSE_FILE = '/home/ninja/workspace/projects/TexCompiler/compose.atlas.generated.yaml'
        TEXCOMPILER_DOCKER_PORT = '8001'
        TEXCOMPILER_TOKEN_CREDENTIAL_ID = 'texcompiler-api-token'
        STATE_DIR = '/var/lib/jenkins/atlas-deploy-state'
    }

    stages {
        stage('Checkout deployment branch main') {
            steps {
                dir('source') {
                    git branch: 'main', url: 'https://github.com/bbinxx/TexCompiler.git'
                }

                script {
                    env.DEPLOY_SHA = sh(
                        script: 'git -C source rev-parse HEAD',
                        returnStdout: true
                    ).trim()

                    def previousSha = sh(
                        script: '''
                            mkdir -p "$STATE_DIR"
                            if [ -r "$STATE_DIR/texcompiler-main.sha" ]; then
                              cat "$STATE_DIR/texcompiler-main.sha"
                            fi
                        ''',
                        returnStdout: true
                    ).trim()

                    env.DEPLOY_REQUIRED = previousSha == env.DEPLOY_SHA ? 'false' : 'true'
                    currentBuild.description = "main ${env.DEPLOY_SHA.take(7)}"
                    echo(env.DEPLOY_REQUIRED == 'true'
                        ? "New main revision detected: ${env.DEPLOY_SHA}"
                        : "main is unchanged; deployment skipped.")
                }
            }
        }

        stage('Preflight and security policy validation') {
            when {
                expression { env.DEPLOY_REQUIRED == 'true' }
            }
            steps {
                withCredentials([
                    string(
                        credentialsId: "${env.TEXCOMPILER_TOKEN_CREDENTIAL_ID}",
                        variable: 'TEXCOMPILER_API_TOKEN'
                    )
                ]) {
                    sh '''
                        set -euo pipefail

                        test -r "$ATLAS_COMPOSE_FILE" || {
                          echo "The existing Atlas-generated Compose file is missing or unreadable."
                          exit 1
                        }
                        test -f "$WORKSPACE/source/Dockerfile"
                        test -f "$WORKSPACE/source/deploy/seccomp.json"

                        # Parse resolved Compose configuration without printing it:
                        # it contains the service token in its environment section.
                        docker compose \
                          --project-name texcompiler \
                          --project-directory "$WORKSPACE/source" \
                          -f "$ATLAS_COMPOSE_FILE" \
                          config --format json | python3 -c '
import json, sys

cfg = json.load(sys.stdin)
services = cfg.get("services", {})
svc = services.get("texcompiler")
if svc is None:
    raise SystemExit("Expected Compose service texcompiler was not found.")

errors = []
if svc.get("image") != "texcompiler:local":
    errors.append("image must remain texcompiler:local")
if str(svc.get("user")) != "10001:10001":
    errors.append("non-root user 10001:10001 is required")
if svc.get("read_only") is not True:
    errors.append("read-only root filesystem is required")
if "ALL" not in {str(x).upper() for x in (svc.get("cap_drop") or [])}:
    errors.append("all Linux capabilities must be dropped")

opts = {str(x).lower() for x in (svc.get("security_opt") or [])}
for flag in ("no-new-privileges:true", "apparmor=unconfined", "systempaths=unconfined"):
    if flag not in opts:
        errors.append("missing security option: " + flag)
if not any(x.startswith("seccomp=") for x in opts):
    errors.append("a service-specific seccomp profile is required")

if int(svc.get("pids_limit") or 0) != 128:
    errors.append("pids limit must remain 128")
mem = svc.get("mem_limit")
try:
    mem_bytes = int(mem)
except (TypeError, ValueError):
    mem_text = str(mem or "").strip().lower()
    mem_bytes = int(float(mem_text[:-1]) * 1024**3) if mem_text.endswith("g") else 0
if mem_bytes != 3 * 1024**3:
    errors.append("memory limit must remain 3 GiB")
try:
    if float(svc.get("cpus") or 0) != 2.0:
        errors.append("CPU limit must remain 2")
except (TypeError, ValueError):
    errors.append("CPU limit must remain 2")

tmpfs = svc.get("tmpfs") or []
tmpfs_paths = list(tmpfs.keys()) if isinstance(tmpfs, dict) else [
    str(item).split(":", 1)[0] for item in tmpfs
]
if "/tmp" not in tmpfs_paths:
    errors.append("private /tmp tmpfs is required")

ports = svc.get("ports") or []
loopback_8001 = any(
    str(p.get("published")) == "8001" and p.get("host_ip") == "127.0.0.1"
    for p in ports if isinstance(p, dict)
)
if not loopback_8001:
    errors.append("port 8001 must remain bound to 127.0.0.1")

if errors:
    print("Compose policy validation failed: " + "; ".join(errors))
    raise SystemExit(1)

print("Compose security and loopback-port policy validated.")
'
                    '''
                }
            }
        }

        stage('Capture rollback image') {
            when {
                expression { env.DEPLOY_REQUIRED == 'true' }
            }
            steps {
                script {
                    env.OLD_IMAGE_ID = sh(
                        script: "docker inspect --format '{{.Image}}' texcompiler-texcompiler-1 2>/dev/null || true",
                        returnStdout: true
                    ).trim()

                    if (env.OLD_IMAGE_ID) {
                        sh "docker image tag '${env.OLD_IMAGE_ID}' texcompiler:atlas-rollback"
                        echo('Previous TexCompiler image captured for rollback.')
                    } else {
                        echo('No existing TexCompiler container; treating this as a first deployment.')
                    }
                }
            }
        }

        stage('Build, deploy and verify') {
            when {
                expression { env.DEPLOY_REQUIRED == 'true' }
            }
            steps {
                withCredentials([
                    string(
                        credentialsId: "${env.TEXCOMPILER_TOKEN_CREDENTIAL_ID}",
                        variable: 'TEXCOMPILER_API_TOKEN'
                    )
                ]) {
                    script {
                        try {
                            sh '''
                                set -euo pipefail

                                docker compose \
                                  --project-name texcompiler \
                                  --project-directory "$WORKSPACE/source" \
                                  -f "$ATLAS_COMPOSE_FILE" \
                                  up -d --build --wait

                                ready=0
                                for attempt in $(seq 1 40); do
                                  if curl --fail --silent --show-error --max-time 5 \
                                      http://127.0.0.1:8001/ready >/dev/null 2>&1; then
                                    ready=1
                                    break
                                  fi
                                  sleep 3
                                done

                                if [ "$ready" -ne 1 ]; then
                                  echo "TexCompiler /ready health check failed."
                                  exit 1
                                fi

                                CID="$(docker compose \
                                  --project-name texcompiler \
                                  --project-directory "$WORKSPACE/source" \
                                  -f "$ATLAS_COMPOSE_FILE" ps -q texcompiler)"
                                test -n "$CID"

                                # Independently verify the effective running
                                # container configuration; never dump its Env.
                                docker inspect "$CID" | python3 -c '
import json, sys

d = json.load(sys.stdin)[0]
cfg = d.get("Config", {})
host = d.get("HostConfig", {})
errors = []

if cfg.get("User") != "10001:10001":
    errors.append("runtime user is not 10001:10001")
if host.get("ReadonlyRootfs") is not True:
    errors.append("runtime root filesystem is not read-only")
if "ALL" not in {str(x).upper() for x in (host.get("CapDrop") or [])}:
    errors.append("runtime capabilities were not all dropped")

opts = {str(x).lower() for x in (host.get("SecurityOpt") or [])}
for flag in ("no-new-privileges:true", "apparmor=unconfined", "systempaths=unconfined"):
    if flag not in opts:
        errors.append("runtime is missing " + flag)
if not any(x.startswith("seccomp=") for x in opts):
    errors.append("runtime seccomp profile is missing")

if int(host.get("PidsLimit") or 0) != 128:
    errors.append("runtime PID limit is not 128")
if int(host.get("Memory") or 0) != 3 * 1024**3:
    errors.append("runtime memory limit is not 3 GiB")
if int(host.get("NanoCpus") or 0) != 2_000_000_000:
    errors.append("runtime CPU limit is not 2")
if "/tmp" not in (host.get("Tmpfs") or {}):
    errors.append("runtime /tmp tmpfs is missing")

bindings = (d.get("NetworkSettings", {}).get("Ports", {}) or {}).get("8000/tcp") or []
if not any(x.get("HostIp") == "127.0.0.1" and x.get("HostPort") == "8001" for x in bindings):
    errors.append("runtime port is not bound to 127.0.0.1:8001")

if errors:
    print("Runtime policy validation failed: " + "; ".join(errors))
    raise SystemExit(1)

print("Running container security and port policy validated.")
'
                            '''
                        } catch (deploymentError) {
                            if (env.OLD_IMAGE_ID?.trim()) {
                                echo('Deployment failed; restoring the previous TexCompiler image.')
                                try {
                                    sh '''
                                        set -euo pipefail
                                        docker image tag "$OLD_IMAGE_ID" texcompiler:local
                                        docker compose \
                                          --project-name texcompiler \
                                          --project-directory "$WORKSPACE/source" \
                                          -f "$ATLAS_COMPOSE_FILE" \
                                          up -d --no-build --force-recreate --wait
                                    '''
                                } catch (rollbackError) {
                                    echo("TexCompiler rollback also failed: ${rollbackError}")
                                }
                            }
                            throw deploymentError
                        }
                    }
                }
            }
        }

        stage('Record deployed revision') {
            when {
                expression { env.DEPLOY_REQUIRED == 'true' }
            }
            steps {
                sh '''
                    set -euo pipefail
                    mkdir -p "$STATE_DIR"
                    printf '%s\\n' "$DEPLOY_SHA" > "$STATE_DIR/texcompiler-main.sha"
                '''
                echo("TexCompiler deployed successfully at ${env.DEPLOY_SHA}.")
            }
        }
    }
}
