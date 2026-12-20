# EKS GitOps Platform

[![CI](https://github.com/AnshSaxena6504/eks-gitops-platform/actions/workflows/ci.yml/badge.svg)](https://github.com/AnshSaxena6504/eks-gitops-platform/actions/workflows/ci.yml)

An end-to-end CI/CD platform for a small Python service: **GitHub Actions** and **Jenkins** test and build it, **Argo CD** deploys it with **GitOps**, and **Terraform** defines the AWS infrastructure (VPC, EKS, ECR).

A developer only ever runs `git push`. Everything after that is automated, and every deployment is a git commit.

## Architecture

```mermaid
flowchart LR
    dev([Developer]) -->|git push| repo[(GitHub repo)]
    repo -->|push / pull request| gha[GitHub Actions<br/>tests + helm lint]
    repo -->|poll SCM| jenkins[Jenkins<br/>test, build, publish image]
    jenkins -->|image gitops-demo:SHA| registry[(Image registry<br/>ECR on AWS, kind locally)]
    jenkins -->|"commit new image tag (skip ci)"| repo
    argocd[Argo CD] -->|pulls desired state| repo
    argocd -->|sync, prune, self-heal| k8s[Kubernetes<br/>EKS on AWS, kind locally]
    k8s -->|pulls image| registry
```

### How a change reaches the cluster

1. A developer pushes code to `main` (or opens a pull request).
2. **GitHub Actions** runs the tests and lints the Helm chart on every push and pull request.
3. **Jenkins** tests the code again, builds `gitops-demo:<commit SHA>` and publishes the image.
4. Jenkins changes one line, `image.tag` in `charts/gitops-demo/values.yaml`, and pushes that commit with `[skip ci]`. It never talks to the cluster.
5. **Argo CD** sees the new commit, renders the Helm chart and rolls out the new image. Pods only receive traffic once their readiness probe on `/health` passes.
6. Argo CD keeps comparing the cluster with git. Manual changes (`kubectl scale`, `kubectl edit`) are reverted, and resources removed from git are pruned.

Rolling back is a `git revert` of the deploy commit.

## Tech stack

| Area | Tools |
|---|---|
| Application | Python 3.14, FastAPI, pytest |
| Container | Docker (slim base, non-root UID 10001, exec-form CMD) |
| CI | GitHub Actions (tests, Helm lint), Jenkins in Docker (Pipeline as Code) |
| CD / GitOps | Argo CD (automated sync, prune, self-heal) |
| Packaging | Helm chart with probes, resource limits and restricted Pod Security |
| Infrastructure | Terraform: S3 remote state with native locking, VPC, EKS 1.36, ECR |
| Local cluster | kind (Kubernetes 1.36) |

## Repository layout

```
app/                    FastAPI service, tests, Dockerfile
charts/gitops-demo/     Helm chart that Argo CD deploys
argocd/                 Argo CD Helm values and the Application manifest
jenkins/                Custom Jenkins image (Docker CLI + Docker Pipeline plugin)
Jenkinsfile             Build pipeline: test, build, publish, bump image tag
.github/workflows/      GitHub Actions CI
terraform/
  bootstrap/            S3 bucket for Terraform state (long-lived)
  ecr/                  Container registry (long-lived)
  infra/                VPC + EKS (created and destroyed per session)
```

## Run it locally (free)

Requirements: Docker, kind, kubectl, Helm.

```bash
# Kubernetes 1.36 cluster in Docker
kind create cluster --name gitops --image kindest/node:v1.36.4

# Argo CD
helm repo add argo https://argoproj.github.io/argo-helm
helm install argocd argo/argo-cd -n argocd --create-namespace \
  --version 10.20.12 -f argocd/values.yaml --wait

# Build the app image and load it into the cluster
docker build -t gitops-demo:$(git rev-parse --short HEAD) app/
kind load docker-image gitops-demo:$(git rev-parse --short HEAD) --name gitops

# Hand the app to Argo CD
kubectl apply -f argocd/apps/gitops-demo.yaml

# Open the Argo CD UI on http://localhost:8082 (user: admin)
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
kubectl port-forward -n argocd svc/argocd-server 8082:80
```

The image tag Argo CD deploys is whatever `charts/gitops-demo/values.yaml` says, so load that tag into kind (or let Jenkins do it).

### Jenkins

```bash
docker build -t jenkins-docker:local jenkins/
docker run -d --name jenkins --restart unless-stopped -p 8080:8080 \
  -v jenkins_home:/var/jenkins_home \
  -v /var/run/docker.sock:/var/run/docker.sock \
  --group-add "$(getent group docker | cut -d: -f3)" \
  jenkins-docker:local
```

Create a Pipeline job from this repo (`Jenkinsfile`, branch `*/main`, Poll SCM `H/5 * * * *`) and add an SSH credential `github-deploy-key` holding a deploy key with write access to the repo.

## Deploy to AWS

**Status:** the Terraform code is written and validated. Applying it is pending AWS account verification, so the pipeline currently runs end to end on kind.

Region `ap-southeast-2` (Sydney). Apply in this order, because the state bucket must exist first:

```bash
cd terraform/bootstrap && terraform init && terraform apply   # S3 state bucket
cd ../ecr             && terraform init && terraform apply   # ECR repository
cd ../infra           && terraform init && terraform apply   # VPC + EKS (about 15 minutes)

aws eks update-kubeconfig --region ap-southeast-2 --name eks-gitops
```

**Cost:** EKS control plane, two t3.medium nodes and one NAT gateway come to about **$0.27/hour**. `infra/` is destroyed after each session (`terraform destroy`), while the state bucket and ECR cost cents per month and stay.

## Design decisions

- **Pull-based deployments.** Jenkins has no cluster credentials. Its only output is a git commit, and Argo CD, running inside the cluster, pulls the change. A compromised CI server cannot change the cluster directly, and git is the audit log of every deploy.
- **Images tagged with the commit SHA, never `latest`.** Every running image points to exact source code. ECR tags are immutable, so a tag can never be overwritten.
- **Breaking the CI loop.** Jenkins commits the new tag with `[skip ci]`. Jenkins skips those commits itself, and GitHub Actions ignores them natively.
- **Least-privilege git access.** Jenkins pushes with a repository-scoped deploy key, not a personal key or token.
- **Two CI systems, two jobs.** GitHub Actions gives fast feedback on every pull request with no server to run. Jenkins runs the build-and-deploy pipeline.
- **Terraform split by lifecycle.** Long-lived resources (state bucket, registry) have their own state, separate from the VPC and cluster that are destroyed after each session. State lives in S3 with versioning, a public-access block, `prevent_destroy` and S3-native locking.
- **Private worker nodes, one NAT gateway.** Nodes have no public IPs. A single NAT keeps costs down; production would use one per availability zone.
- **Probes that match their purpose.** Readiness keeps traffic away from pods that are still starting. Liveness only restarts a hung process and never depends on a database.
- **No CPU limit, but a memory limit.** CPU limits throttle the app even when the node has spare capacity; memory cannot be throttled, so a leaking pod is stopped before it affects the node.

## Security

- Containers run as non-root (UID 10001) with a read-only root filesystem, no privilege escalation and all Linux capabilities dropped. The namespace enforces the Kubernetes **restricted** Pod Security Standard.
- Kubernetes Secrets are encrypted with a dedicated KMS key on EKS, and ECR scans images for known vulnerabilities on push.
- The GitHub Actions token is read-only (`permissions: contents: read`).
- Known local-only trade-off: Jenkins builds images through the host's Docker socket, which is root-equivalent. A production setup would build with Kaniko or BuildKit on Kubernetes agents.

## What I would improve next

- Push images to ECR from GitHub Actions using OIDC, so CI holds no AWS keys.
- Separate config repository with pull-request approval for production.
- Argo CD Image Updater or GitHub webhooks instead of polling.
- Prometheus and Grafana for metrics, and alerts on failed syncs.
- Manage Terraform through a pipeline (Atlantis or similar) instead of local applies.
