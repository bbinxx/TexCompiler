// Jenkinsfile — clone + Docker Compose deploy
pipeline {
    agent any                               // executor must have Docker + Compose

    options {
        timestamps()
        disableConcurrentBuilds()
        timeout(time: 20, unit: 'MINUTES')
    }

    environment {
        COMPOSE_PROJECT_NAME = 'texcompiler'
        TEXCOMPILER_PORT     = '8001'
        // compose.yaml reads ${TEXCOMPILER_API_TOKEN:-} and defaults to empty,
        // and public compilation works without a token. To deploy with a token,
        // bind it here once the Jenkins credential exists:
        //   TEXCOMPILER_API_TOKEN = credentials('texcompiler-api-token')
    }

    stages {
        stage('Clone') {
            steps {
                checkout scm                // if the job is SCM-backed (GitHub/GitLab hook)
                // otherwise, explicit clone:
                // git branch: 'dev', url: 'https://github.com/bbinxx/TexCompiler.git'
            }
        }

        stage('Docker deploy') {
            steps {
                sh '''
                    set -euo pipefail
                    docker compose build
                    docker compose up -d --wait
                '''
            }
        }

        stage('Verify') {
            steps {
                sh '''
                    set -euo pipefail
                    curl -fsS --max-time 5 http://127.0.0.1:8001/ready
                    docker compose ps
                '''
            }
        }
    }

    post {
        failure {
            // Runs after an early abort too, when the pipeline may have already
            // left the node block; tolerate a missing node/FilePath context.
            script {
                try {
                    sh 'docker compose ps; docker compose logs --tail 100 texcompiler'
                } catch (diagnosticsError) {
                    echo "Diagnostics skipped: ${diagnosticsError.message}"
                }
            }
        }
    }
}
