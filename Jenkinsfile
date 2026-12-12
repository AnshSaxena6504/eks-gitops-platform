pipeline {
    agent any

    stages {
        stage('Test') {
            agent {
                docker {
                    image 'python:3.14-slim'
                    reuseNode true
                }
            }
            steps {
                dir('app') {
                    sh '''
                        python -m venv .venv
                        .venv/bin/pip install --no-cache-dir -r requirements-dev.txt
                        .venv/bin/python -m pytest -v
                    '''
                }
            }
        }

        stage('Build image') {
            steps {
                sh "docker build -t gitops-demo:${env.GIT_COMMIT.take(7)} app/"
            }
        }
    }
}
