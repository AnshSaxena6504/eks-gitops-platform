def skipCi = false

pipeline {
    agent any

    environment {
        IMAGE        = 'gitops-demo'
        REPO         = 'git@github.com:AnshSaxena6504/eks-gitops-platform.git'
        AWS_REGION   = 'ap-southeast-2'
        ECR_REGISTRY = '706696169933.dkr.ecr.ap-southeast-2.amazonaws.com'
    }

    stages {
        stage('Check for [skip ci]') {
            steps {
                script {
                    def msg = sh(script: 'git log -1 --pretty=%B', returnStdout: true).trim()
                    if (msg.contains('[skip ci]')) {
                        skipCi = true
                        currentBuild.result = 'NOT_BUILT'
                        echo 'Latest commit was made by this pipeline; skipping the build.'
                    }
                }
            }
        }

        stage('Test') {
            when {
                beforeAgent true
                expression { !skipCi }
            }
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
            when { expression { !skipCi } }
            steps {
                script {
                    env.TAG = env.GIT_COMMIT.take(7)
                }
                sh 'docker build --pull --provenance=false -t ${IMAGE}:${TAG} app/'
            }
        }

        stage('Push to ECR') {
            when { expression { !skipCi } }
            steps {
                withCredentials([usernamePassword(credentialsId: 'aws-ecr-push', usernameVariable: 'AWS_ACCESS_KEY_ID', passwordVariable: 'AWS_SECRET_ACCESS_KEY')]) {
                    sh '''
                        docker run --rm -e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY amazon/aws-cli \
                            ecr get-login-password --region "$AWS_REGION" \
                          | docker login --username AWS --password-stdin "$ECR_REGISTRY"
                        docker tag "$IMAGE:$TAG" "$ECR_REGISTRY/$IMAGE:$TAG"
                        docker push "$ECR_REGISTRY/$IMAGE:$TAG"
                        docker logout "$ECR_REGISTRY"
                    '''
                }
            }
        }

        stage('Refresh ECR pull secret in kind') {
            when { expression { !skipCi } }
            steps {
                withCredentials([usernamePassword(credentialsId: 'aws-ecr-push', usernameVariable: 'AWS_ACCESS_KEY_ID', passwordVariable: 'AWS_SECRET_ACCESS_KEY')]) {
                    sh '''
                        # ECR tokens last 12h, so renew the cluster's login before deploying
                        TOKEN=$(docker run --rm -e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY amazon/aws-cli \
                            ecr get-login-password --region "$AWS_REGION")
                        AUTH=$(printf 'AWS:%s' "$TOKEN" | base64 -w0)
                        CFG=$(printf '{"auths":{"%s":{"auth":"%s"}}}' "$ECR_REGISTRY" "$AUTH" | base64 -w0)
                        printf 'apiVersion: v1\\nkind: Secret\\nmetadata:\\n  name: ecr-pull\\n  namespace: gitops-demo\\ntype: kubernetes.io/dockerconfigjson\\ndata:\\n  .dockerconfigjson: %s\\n' "$CFG" \
                          | docker exec -i gitops-control-plane kubectl --kubeconfig=/etc/kubernetes/admin.conf apply -f -
                    '''
                }
            }
        }

        stage('Update image tag in git') {
            when { expression { !skipCi } }
            steps {
                withCredentials([sshUserPrivateKey(credentialsId: 'github-deploy-key', keyFileVariable: 'SSH_KEY')]) {
                    sh '''
                        export GIT_SSH_COMMAND="ssh -i $SSH_KEY -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new"
                        git config user.name "Jenkins"
                        git config user.email "jenkins@localhost"
                        git fetch "$REPO" main
                        git checkout -B main FETCH_HEAD
                        sed -i "s/^  tag: .*/  tag: \\"${TAG}\\"/" charts/gitops-demo/values.yaml
                        git add charts/gitops-demo/values.yaml
                        if git diff --cached --quiet; then
                            echo "Image tag is already ${TAG}; nothing to commit."
                            exit 0
                        fi
                        git commit -m "Deploy gitops-demo:${TAG} [skip ci]"
                        git push "$REPO" main
                    '''
                }
            }
        }
    }
}
