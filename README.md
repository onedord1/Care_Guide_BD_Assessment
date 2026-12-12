# DevOps Task

A small Go web service taken from source code to a monitored, secured and automated deployment.

| Part | What is used | Where |
|---|---|---|
| App | Go, 20.7 MB distroless image (4.9 MB compressed) | [`app/`](app) |
| Local run | Docker Compose, with a `monitoring` profile | [`docker-compose.yml`](docker-compose.yml) |
| Observability | Prometheus, Grafana, Loki, Alloy, Node Exporter, cAdvisor | [`monitoring/`](monitoring) |
| CI/CD | GitHub Actions, GHCR, Trivy, Cosign | [`.github/workflows/`](.github/workflows) |
| AWS | Terraform: VPC, EC2, IAM, CloudWatch Logs | [`infrastructure/`](infrastructure) |
| Kubernetes | Plain KYAML manifests on kind, Traefik Ingress | [`k8s/`](k8s) |
| Automation | Bash health check with a systemd timer | [`scripts/`](scripts) |

**Contents:** [Architecture](#architecture) · [Run locally](#run-locally) · [Observability](#observability) · [Tests](#tests) · [Health script](#health-script) · [Kubernetes](#kubernetes) · [Deploy to AWS](#deploy-to-aws) · [CI/CD](#cicd) · [Deployment and rollback](#deployment--rollback-strategy) · [Design decisions](#design-decisions) · [Security](#security-considerations) · [Cost](#monthly-aws-cost-estimate) · [What I would improve](#what-i-would-improve-with-more-time) · [AI tools](#use-of-ai-tools)

## Where to start

| You want to | You need | Go to |
|---|---|---|
| Run the app and the dashboards | Docker | [Run locally](#run-locally) |
| Run it on Kubernetes on your machine | Docker, kind, kubectl, Helm | [Kubernetes](#kubernetes) |
| Run it on AWS with the pipeline | An AWS account and this repository on GitHub | [Deploy to AWS](#deploy-to-aws) |

The three are independent, so you can do only one of them.

## Architecture

### From commit to EC2

```mermaid
flowchart LR
  dev[Commit on a branch] --> pr

  subgraph pr[Pull request checks]
    direction TB
    lint[Lint: Go, Dockerfile, shell] ~~~ test[Unit tests and coverage]
    test ~~~ scan[Build image, Trivy scan]
    scan ~~~ conf[Validate Terraform, K8s, monitoring]
  end

  pr -->|merge to main| build[Build amd64 + arm64<br/>scan, push, sign]
  build --> ghcr[(GHCR<br/>1.0.42 and commit SHA)]
  build --> deploy[Deploy job]
  deploy -->|OIDC, no stored keys| ssm[AWS SSM]
  ssm --> ec2

  subgraph ec2[EC2 server]
    script[deploy_app.sh] --> smoke{/health OK?}
    smoke -->|yes| new[New version runs]
    smoke -->|no| old[Previous version restored,<br/>job fails]
  end

  ghcr -.->|pull| script
  new --> cw[CloudWatch Logs]
```

### Kubernetes

```mermaid
flowchart LR
  user[Client] --> ing[Ingress<br/>Traefik] --> svc[Service] --> pods[2 to 6 app pods]
  cm[ConfigMap] --> pods
  secret[Secret] --> pods
  ms[metrics-server] -->|CPU| hpa[HorizontalPodAutoscaler] -->|scales| pods
```

### Observability

```mermaid
flowchart LR
  subgraph internal[Internal Docker network]
    app[App<br/>/metrics] --> prom[Prometheus<br/>metrics, alert rules]
    node[Node Exporter<br/>host metrics] --> prom
    cad[cAdvisor<br/>container metrics] --> prom
    logs[Logs of all containers] -->|Docker API| alloy[Alloy<br/>parses JSON] --> loki[Loki]
    prom --> graf[Grafana]
    loki --> graf
  end
  graf -->|only exposed monitoring port| you[You]
```

## Run locally

You need Linux, Git and Docker with Compose v2.24 or newer. The app also runs on macOS and Windows, but there the host metrics describe Docker's virtual machine.

```bash
git clone https://github.com/onedord1/simple_assingment_project.git devops-task && cd devops-task
cp .env.example .env     # then change DEMO_TOKEN and GRAFANA_ADMIN_PASSWORD
docker compose --profile monitoring up -d --build --wait
```

This starts the app and the monitoring stack. The monitoring services belong to the Compose profile `monitoring`, so without `--profile monitoring` only the app starts.

| What | Address |
|---|---|
| App | <http://localhost:8080/>, [`/health`](http://localhost:8080/health), [`/metrics`](http://localhost:8080/metrics) |
| Grafana | <http://localhost:3001>, log in with the user and password from `.env` |

In Grafana, open **Dashboards > DevOps Task**. Stop everything with `docker compose --profile monitoring down`, and add `-v` to delete the stored data too. Without the profile, `down` stops only the app.

### App configuration

| Variable | Default | Meaning |
|---|---|---|
| `PORT` | `8080` | Port the app listens on |
| `LOG_LEVEL` | `info` | `debug`, `info`, `warn` or `error` |
| `APP_ENV` | `local` | Environment name, shown in logs and metrics |
| `SHUTDOWN_TIMEOUT` | `10s` | How long open requests may take to finish after SIGTERM |
| `DEMO_TOKEN` | empty | Turns on `GET /demo/error`, see below. Empty means the endpoint does not exist. |

`/demo/error` is an addition to the task. It returns a 500 when the `X-Demo-Token` header is correct, so that dashboards and alerts can be tested with real errors.

## Observability

### Dashboards

They are provisioned from [`monitoring/grafana/`](monitoring/grafana), so nothing is set up by hand.

**Application:** request rate, error rate, latency, and the app's logs in the same view. This screenshot was taken during a test error spike, with the `HighErrorRate` alert firing.

![Application dashboard](docs/screenshots/application.png)

**Host:** CPU, memory, disk and network from Node Exporter.

![Host dashboard](docs/screenshots/host.png)

**Containers:** CPU and memory per container from cAdvisor, including memory relative to the limit.

![Containers dashboard](docs/screenshots/containers.png)

### "An error spike appears on the Application dashboard. How do you find the cause?"

To try it, create a spike first. It takes about 3 minutes until the alert fires:

```bash
source .env
for i in $(seq 600); do
  curl -s -o /dev/null localhost:8080/
  curl -s -o /dev/null -H "X-Demo-Token: $DEMO_TOKEN" localhost:8080/demo/error
  sleep 0.5
done
```

1. **How bad is it?** *Error rate* shows the share of failing requests, and *Request rate by status* shows whether traffic changed too. More traffic suggests overload. The same traffic suggests a bug or a bad release.
2. **When did it start?** Drag over the start of the spike. Every panel, including the logs, zooms to that time.
3. **What fails?** Set **Level** to `ERROR`. The logs panel now shows only failed requests with their path. If one path dominates, put it in **Path** to see all its requests.
4. **Is it a new release?** Open a log line. Its `version` field shows which version failed. If errors began with a new version, [roll back](#deployment--rollback-strategy) first and investigate afterwards.
5. **Is it a resource problem?** Open **Containers** and **Host** from the links at the top, which keep the same time range. Look for the app near its memory limit, a CPU peak or a full disk.
6. **Confirm the fix.** The error rate returns to 0% and the alert clears.

### Alerts

The rules are in [`alerts.yml`](monitoring/prometheus/alerts.yml). Firing alerts are listed on the Application dashboard.

| Alert | Condition | For | Why |
|---|---|---|---|
| `AppDown` | Scrape fails | 1m | Users are affected, so it must be fast. 4 failed scrapes rule out a restart or one lost scrape. |
| `HighErrorRate` | Over 5% of requests return 5xx | 2m | Normal is close to 0%. Health checks are excluded, because they always succeed and would hide errors. |
| `HighLatency` | p95 over 500 ms | 5m | The app answers in under 1 ms, so this is far from normal. 5 minutes ignores short peaks. |
| `HostDiskAlmostFull` | Over 80% | 10m | Disks fill slowly, so 80% leaves time to act. 10 minutes ignores temporary files. |
| `HostMemoryHigh` | Over 90% | 5m | Uses available memory, which already counts reclaimable cache, so 90% is real pressure. |
| `ContainerMemoryNearLimit` | Over 85% of the limit | 5m | At 100% the kernel kills the container. This warns before that. |
| `MonitoringTargetDown` | Scrape of a monitoring tool fails | 5m | Dashboards would be blind, but users are not affected, so it is only a warning. |

### Log labels

Loki creates one stream per combination of label values, so many values make it slow. That decides what becomes a label:

| Field | Stored as | Why |
|---|---|---|
| `level`, `environment`, `service`, `project`, `container` | Label | Few possible values, and used in almost every search |
| `path`, `method`, `status` | Structured metadata | A client can send any path. It stays filterable, but does not create streams. |
| Everything else | Log line | Read on demand with `\| json` |

### Host access

| Tool | Access | Why |
|---|---|---|
| Node Exporter | `/proc/stat`, `loadavg`, `meminfo`, `/proc/1/mountinfo` (read-only) | Host CPU, load, memory and the list of filesystems. Only these files are mounted, not all of `/proc`. |
| | `/proc/1/net` (read-only) | Network counters of the host. The container's own copy would show only the container's network. |
| | `/` (read-only) | Free space of each filesystem |
| | No capabilities, read-only root filesystem | It needs neither |
| cAdvisor | `/`, `/sys`, `/var/run`, `/var/lib/docker` (read-only) | Container CPU and memory from cgroups, names from the Docker API. It does **not** run privileged. |
| Alloy | `/var/run/docker.sock` | Finds containers and reads their logs |

Access to the Docker socket is equal to root on the host, even when it is mounted read-only. That applies to Alloy and, through `/var/run`, to cAdvisor. Both are therefore only on the internal network, which has no route in or out.

Prometheus and Loki both keep data for 7 days, set in [`prometheus.yml`](monitoring/prometheus/prometheus.yml) and [Loki's `config.yml`](monitoring/loki/config.yml).

## Tests

```bash
cd app && go test -race -cover ./...     # needs Go 1.21+, which downloads the right version itself
```

Without Go installed:

```bash
docker run --rm -v "$PWD/app:/src" -w /src golang:1.27.5-alpine3.25 go test -cover ./...
```

## Health script

```bash
./scripts/system_health.sh                                  # text
./scripts/system_health.sh --json --disk 80 --cpu 90 --mem 85   # JSON and own limits
./scripts/system_health.sh --help                           # all options
```

| Exit code | Meaning |
|---|---|
| 0 | Healthy |
| 1 | Warning: above `--cpu`, `--mem` or `--disk` |
| 2 | Critical: above `--critical` (95%) |
| 3 | The check could not run, for example because of a wrong option |

Each run is added to `health_log.txt`. Above 1 MB the file is rotated, and 5 old files are kept. If `HEALTH_WEBHOOK_URL` is set, warnings are also sent to Slack or Discord.

To run it every 5 minutes on a server:

```bash
sudo install -m 755 scripts/system_health.sh /usr/local/bin/
sudo cp scripts/systemd/system-health.* /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now system-health.timer
sudo tail /var/log/system-health/health_log.txt
```

## Kubernetes

You need Docker, [kind](https://kind.sigs.k8s.io/), kubectl, Helm and OpenSSL. One script creates the cluster, installs Traefik and metrics-server, and deploys the app:

```bash
./scripts/kind_up.sh
curl http://app.localhost:8081/
kubectl --context kind-devops-task -n devops-task get pods,svc,ingress,hpa
```

The scripts always name the kind cluster, so another cluster in your kubeconfig is never touched. Delete it with `kind delete cluster --name devops-task`.

The script applies plain manifests. On a running cluster, the same step by hand is:

```bash
kubectl --context kind-devops-task apply -f k8s/namespace.yaml -f k8s/
```

**Configuration and secrets:** the Deployment reads all its settings from two objects:

| Object | File | In Git |
|---|---|---|
| ConfigMap `app-config` | [`configmap.yaml`](k8s/configmap.yaml) | Yes |
| Secret `app-secret` | `secret.yaml` | No, it is gitignored. [`secret.yaml.example`](k8s/secret.yaml.example) shows its content |

`kind_up.sh` creates `secret.yaml` from the example with a random value, if it does not exist. After changing either object, apply it and run `kubectl --context kind-devops-task -n devops-task rollout restart deployment/app`, because pods read these values only when they start.

**Format:** the manifests are written in [KYAML](https://kubernetes.io/docs/reference/encodings/kyaml/), a strict subset of YAML. Every string is quoted and the structure comes from brackets, so a wrong indent or a value like `no` cannot change the meaning. It works with every YAML tool.

### Zero-downtime update and rollback

[`rollout_demo.sh`](scripts/rollout_demo.sh) updates to 1.1.0 and rolls back, while sending requests without a pause:

```bash
./scripts/rollout_demo.sh
```

```text
# Version before: 1.0.0
$ kubectl set image deployment/app app=devops-task-app:1.1.0
deployment.apps/app image updated
$ kubectl rollout status deployment/app --timeout=120s
Waiting for deployment "app" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "app" rollout to finish: 1 old replicas are pending termination...
deployment "app" successfully rolled out
# Version after the update: 1.1.0
$ kubectl rollout history deployment/app
deployment.apps/app 
REVISION  CHANGE-CAUSE
1         <none>
2         <none>

$ kubectl rollout undo deployment/app
deployment.apps/app rolled back
$ kubectl rollout status deployment/app --timeout=120s
Waiting for deployment "app" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "app" rollout to finish: 1 old replicas are pending termination...
deployment "app" successfully rolled out
# Version after the rollback: 1.0.0
# Requests sent during the demo: 2710, failed: 0
```

No request failed because of three settings that work together:

- `maxUnavailable: 0` starts a new pod before an old one stops.
- The readiness probe sends traffic to a pod only once `/health` answers.
- The `preStop` sleep keeps an old pod serving for 5 seconds, while the Ingress stops using it. Then the app finishes its open requests.

Under load, the autoscaler went from 2 to 6 pods in about 30 seconds.

### What would change on EKS

| Topic | Here | On EKS |
|---|---|---|
| Ingress | Traefik on a node port | AWS Load Balancer Controller, which creates an ALB with a TLS certificate from ACM |
| Secrets | Gitignored file | AWS Secrets Manager, synced by External Secrets Operator |
| AWS permissions | None | A role per service account with EKS Pod Identity or IRSA, instead of sharing the node's role |
| Nodes | One container | Karpenter adds and removes nodes, spread over 3 zones |
| Availability | 2 pods on one node | Topology spread constraints and a PodDisruptionBudget |
| Deployment | `kubectl apply` | Argo CD, so that Git is the source of truth |
| Monitoring | Compose stack | kube-prometheus-stack, or the managed Prometheus and Grafana |

## Deploy to AWS

This takes two parts: first the infrastructure, then the app. Follow the steps in order, because each one needs the one before.

| Step | What | Where | How often |
|---|---|---|---|
| | **Part 1: infrastructure** | | |
| [1](#step-1-create-the-state-bucket) | Create the S3 bucket for the Terraform state | Your machine | Once |
| [2](#step-2-connect-github-to-aws) | Apply `global/iam`, which lets GitHub log in to AWS | Your machine | Once |
| [3](#step-3-add-the-github-settings) | Add the secrets and variables | GitHub settings | Once per environment |
| [4](#step-4-create-the-server) | Create the network and the server | GitHub Actions | Once per environment |
| | **Part 2: app** | | |
| [5](#step-5-make-the-image-public) | Make the image public | GitHub settings | Once |
| [6](#step-6-deploy-the-app) | Turn on deployments and deploy | GitHub Actions | Then automatic on every merge |

The steps use `staging`, because every merge to `main` is deployed there. `dev` and `prod` work the same way: repeat steps 3 and 4 with their names.

**You need:**
- This code on the `main` branch of a public GitHub repository. Merging it also builds the first image.
- An AWS account, and the AWS CLI logged in as an administrator. Only steps 1 and 2 use this login.
- Terraform 1.11 or newer, `curl` and `jq`.

### Step 1: create the state bucket

Terraform stores what it has created in an S3 bucket, and cannot create that bucket itself. Bucket names are unique worldwide, so choose your own:

```bash
./scripts/bootstrap_state.sh <bucket name> <region>
```

The bucket keeps old versions and blocks public access. Running the script again is safe.

### Step 2: connect GitHub to AWS

This creates the trust between GitHub and AWS, and two roles for each environment. It runs on your machine because GitHub has no access to AWS yet.

1. Create the values file:

   ```bash
   cd infrastructure/global/iam
   cp terraform.tfvars.example terraform.tfvars
   ```

2. Fill in `terraform.tfvars`:

   | Value | What to enter |
   |---|---|
   | `aws_region` | The region for everything, for example `ap-south-1` |
   | `project` | Keep `devops-task`. The deploy workflow finds the server by this name. |
   | `environments` | Keep `["dev", "staging", "prod"]`. Roles cost nothing. |
   | `state_bucket` | The bucket name from step 1 |
   | `github_subject` | The output of the command below |
   | `create_oidc_provider` | `true`, or `false` if the AWS account already has the GitHub provider |

   ```bash
   curl -fsS https://api.github.com/repos/OWNER/REPO |
     jq -r '"repo:\(.owner.login)@\(.owner.id)/\(.name)@\(.id)"'
   ```

   If it prints an error instead, the repository is still private (404), or GitHub's hourly limit is reached (403).

   To check the two IDs of this repository:

   ```bash
   curl -fsS https://api.github.com/repos/onedord1/Care_Guide_BD_Assessment | jq '{repo_id: .id, owner_id: .owner.id}'
   ```

   ```json
   {
     "repo_id": 1493950243,
     "owner_id": 194591517
   }
   ```

   So the value for this repository is:

   ```hcl
   github_subject = "repo:onedord1@194591517/Care_Guide_BD_Assessment@1493950243"
   ```

3. Apply it:

   ```bash
   terraform init -backend-config="bucket=<bucket name>" -backend-config="region=<region>"
   terraform apply
   ```

The output shows the role ARNs that step 3 needs. `terraform output` shows them again.

Run this step again only to add an environment, to change what GitHub may do, or after recreating the repository, because the trust contains its ID.

### Step 3: add the GitHub settings

**How many:** 6 settings for one environment, or 12 for all three.

| # | Name | Type | Level | Value |
|---|---|---|---|---|
| 1 | `TF_STATE_BUCKET` | Secret | Repository | The bucket name from step 1 |
| 2 | `AWS_REGION` | Variable | Repository | The region, for example `ap-south-1` |
| 3 | `DEPLOY_ENABLED` | Variable | Repository | `false` for now. Step 6 changes it. |
| 4 | `AWS_TERRAFORM_ROLE_ARN` | Secret | Environment | This environment's ARN from `terraform_role_arns` |
| 5 | `AWS_DEPLOY_ROLE_ARN` | Secret | Environment | This environment's ARN from `deploy_role_arns` |
| 6 | `TERRAFORM_TFVARS` | Secret | Environment | All 12 Terraform values, see below |

| | Repository (shared) | Per environment | Total |
|---|---|---|---|
| Only `staging` | 1 secret, 2 variables | 3 secrets | **4 secrets, 2 variables** |
| `dev`, `staging` and `prod` | 1 secret, 2 variables | 3 × 3 secrets | **10 secrets, 2 variables** |

**Where to add them**
1. **Repository:** open **Settings > Secrets and variables > Actions**. Secrets and variables have separate tabs.
2. **Environment:** open **Settings > Environments**, create `staging`, and add its 3 secrets. The name must match exactly, because the AWS roles check it. For `prod`, also add a required reviewer.

No AWS key is needed, and GitHub provides the login for its image registry by itself.

**The secret `TERRAFORM_TFVARS`** holds a whole `terraform.tfvars` file, so no Terraform value is written in the code or the workflow. Copy [`terraform.tfvars.example`](infrastructure/environments/staging/terraform.tfvars.example), change the values, and paste the whole text into the secret:

```hcl
aws_region  = "ap-south-1"
project     = "devops-task"
environment = "staging"

# Network
vpc_cidr           = "10.20.0.0/16"
public_subnet_cidr = "10.20.1.0/24"
app_port           = 80
allowed_cidrs      = ["0.0.0.0/0"]

# Server and app
instance_type      = "t3.micro"
root_volume_gb     = 10
app_image          = "ghcr.io/OWNER/REPO:1.0.1"
log_level          = "info"
log_retention_days = 14
```

| Value | Meaning |
|---|---|
| `aws_region`, `project`, `environment` | Where it runs, and the names and tags of the resources. Use the same region and project as in step 2. |
| `vpc_cidr`, `public_subnet_cidr` | Address ranges of the network. The subnet must be inside the VPC. |
| `app_port`, `allowed_cidrs` | The open port, and who may reach it |
| `instance_type`, `root_volume_gb` | Size of the server and its disk |
| `app_image` | Image for the first start. Later versions come from the pipeline. |
| `log_level`, `log_retention_days` | How much the app logs, and how long CloudWatch keeps it |

To change a value later, update the secret and run step 4 again. Two values are different: the server reads `app_port` and `log_level` only at its first start, so after changing them, run `destroy` and then `apply`. If a value is missing, the plan fails and names it.

### Step 4: create the server

1. Open **Actions > Terraform > Run workflow**. Choose `staging` and `plan`, and read what it would create: 14 resources.
2. Run it again with `staging` and `apply`. The log ends with `app_url`, the address of the app.

The server installs Docker by itself, which takes a few minutes. If it cannot download `app_image` yet, it runs without the app until step 6.

<details>
<summary>The same from your machine, without GitHub</summary>

```bash
cd infrastructure/environments/staging
cp terraform.tfvars.example terraform.tfvars           # then fill in the values
terraform init -backend-config="bucket=<bucket name>" -backend-config="region=<region>"
terraform plan -out=tfplan
terraform apply tfplan
```

</details>

### Step 5: make the image public

The server downloads the image without a password. Open the package on your GitHub profile under **Packages**, then **Package settings > Change visibility > Public**. The page of the package also lists its versions, for example `1.0.7`.

### Step 6: deploy the app

1. Change the repository variable `DEPLOY_ENABLED` to `true`.
2. Open **Actions > Build and deploy > Run workflow**. Choose `staging` and an existing version.
3. Check the app with the `app_url` from step 4:

   ```bash
   curl <app_url>/health
   ```

From now on, every merge to `main` that changes more than documentation builds a new version and deploys it to `staging`. How a version reaches `prod` is described in [Deployment and rollback](#deployment--rollback-strategy).

### Remove everything

Go in the opposite order. GitHub needs the roles to remove the server, so `global/iam` goes last:

1. Change `DEPLOY_ENABLED` to `false`.
2. Run **Actions > Terraform** with `destroy` for each environment you created.
3. On your machine, run `terraform destroy` in `infrastructure/global/iam`.
4. Delete the state bucket in the S3 console. It has versioning, so empty it first.

### How the Terraform code is organised

```text
infrastructure/
├── modules/            all resources, with no environment-specific values
│   ├── networking/     VPC, public subnet, security group
│   ├── compute/        EC2, IAM role, CloudWatch log group, deploy document
│   └── github-iam/     GitHub OIDC provider, and roles for each environment
├── environments/       each one uses networking and compute, with its own state
│   ├── dev/
│   ├── staging/
│   └── prod/
└── global/
    └── iam/            uses github-iam, run once per AWS account
```

Terraform runs in `global/iam` and in each environment, never in `modules/`. The three environments contain the same code and differ only in their values.

## CI/CD

| Workflow | Starts on | What it does |
|---|---|---|
| [`pr.yml`](.github/workflows/pr.yml) | Pull request | Lints Go, Dockerfile and shell. Runs tests and fails below 70% coverage. Builds the image and fails on CRITICAL vulnerabilities. Validates Compose, Prometheus, Alloy, Kubernetes and Terraform files. |
| [`deploy.yml`](.github/workflows/deploy.yml) | Push to `main` | Scans, builds for amd64 and arm64 with layer caching, pushes to GHCR with an SBOM, signs, and deploys to staging. |
| | By hand | Deploys an existing version to any environment: promotion or rollback. |
| [`terraform.yml`](.github/workflows/terraform.yml) | By hand | `plan`, `apply` or `destroy` for one environment. |

[How the CI/CD works](docs/ci-cd.md) explains every workflow in detail, with diagrams.

## Deployment & Rollback Strategy

**How a release reaches production**

1. A pull request must pass all checks before it is merged.
2. The merge builds one image, for example `1.0.42`, and deploys it to staging.
3. After a check on staging, someone starts **Build and deploy** by hand with `prod` and `1.0.42`. A reviewer approves it. The image is not rebuilt, so production gets exactly what was tested.

**What happens on the server:** the pipeline asks SSM to run [`deploy_app.sh`](infrastructure/modules/compute/deploy_app.sh). It pulls the new image, replaces the container and tests `/health`, with up to 10 retries.

**Rollback**

| Where | Automatic | By hand |
|---|---|---|
| EC2 | If `/health` fails, the script starts the previous image again and the job fails, so it is noticed | Run **Build and deploy** with an older version |
| Kubernetes | A pod that is not ready gets no traffic, so the update stops while the old pods keep serving | `kubectl rollout undo deployment/app` |

With one server there is a short gap of a few seconds while the container is replaced. Avoiding it needs a load balancer and a second server, or Kubernetes as shown above.

## Design Decisions

| Decision | Alternative | Why |
|---|---|---|
| **Go** | Python, Node.js | One static file, so the image needs no runtime. It cross-compiles, so arm64 builds need no emulation. |
| **Distroless** | Alpine | No shell and no package manager, so there is less to attack and patch. The downside is harder debugging: the app has its own `healthcheck` command because there is no `curl`. |
| **EC2** | ECS, EKS | The task asks for it, and it is the cheapest. ECS Fargate would be my choice for one service in production, as there are no servers to patch. EKS is worth its fixed cost only with many services. |
| **SSM** | SSH | No open port, no key to protect, and every command is recorded. |
| **GHCR** | ECR | The pipeline needs no extra secret, and images stay available after the AWS resources are destroyed. ECR fits better if images must be private to the AWS account. |
| **Version = `VERSION` + run number**, plus commit SHA | `latest`, Git tags | Every merge gets a new, readable and unique version without manual work, and the SHA leads to the code. `latest` is not used, as it does not say what is running. |
| **Secrets in GitHub environments** | Committed tfvars | Each environment has its own values and approval rules. The downside is that changes to them are not visible in pull requests, so the `.example` files document every value. |
| **A folder per environment** | Terraform workspaces | Each environment has its own state and can differ. The price is some repeated code, kept small by the modules. |
| **Network and server in one state** | A state for each | One plan, one apply and one secret per environment, and Terraform orders the steps. Separate states make sense when different teams own them or several apps share the network. |
| **State locking in S3** (`use_lockfile`) | DynamoDB table | S3 does the locking itself, so there is one resource less. Terraform has deprecated the DynamoDB option. |
| **Plain Kubernetes manifests** | Kustomize, Helm | There is one local environment, so there is nothing to overlay. What is in the file is what runs. Several environments would justify Kustomize or Helm. |
| **Own VPC with a public subnet** | Private subnet with NAT | A NAT gateway costs more than the server. The security group opens only the app port. |
| **Traefik** | ingress-nginx | ingress-nginx has been retired and gets no more security fixes. |
| **`path` as structured metadata** | Label | See [Log labels](#log-labels). |

## Security Considerations

**Secrets**
- Nothing secret is committed. `.env`, `*.tfvars` and `k8s/secret.yaml` are gitignored, and only examples are in Git.
- GitHub gets AWS access for one job at a time through OIDC. Each role accepts only its own environment of this repository.

**Images**
- Trivy blocks CRITICAL vulnerabilities on pull requests and again before every push.
- Base images are pinned by digest, and GitHub Actions by commit, so a moved tag cannot change the build.
- Images are signed with Cosign and have an SBOM. To verify one:

  ```bash
  cosign verify ghcr.io/OWNER/REPO:1.0.42 \
    --certificate-oidc-issuer https://token.actions.githubusercontent.com \
    --certificate-identity https://github.com/OWNER/REPO/.github/workflows/deploy.yml@refs/heads/main
  ```

**Containers** run as a non-root user, with a read-only filesystem, no capabilities and resource limits. In Kubernetes, the namespace enforces the `restricted` Pod Security Standard.

**IAM**
- The server may only write to its own log group and receive SSM commands.
- The deploy role may only run one command document, on servers of its own environment. That document accepts only an image name, so the pipeline cannot run other commands.
- The Terraform role is wider, as it must create resources. It can write the policy of the server's role, so it should be treated as an administrator role. A permissions boundary would close this.

**Network**
- The server opens only the app port, and allows only HTTPS out. The instance metadata service requires IMDSv2 and cannot be reached from containers.
- Locally, only the app and Grafana are reachable. Grafana listens only on `127.0.0.1`.
- The app is served over plain HTTP, as there is no domain. Production needs TLS.

## Monthly AWS Cost Estimate

For production in `ap-south-1`, with on-demand prices from December 2026:

| Item | Calculation | USD |
|---|---|---|
| EC2 `t3.small` | 730 h × 0.0224 | 16.35 |
| Public IPv4 address | 730 h × 0.005 | 3.65 |
| CloudWatch Logs | 5 GB × 0.67, plus storage | 3.50 |
| Disk | 10 GB gp3 × 0.0912 | 0.91 |
| State bucket, SSM, IAM | | under 0.10 |
| **Total** | | **about 25** |

Outgoing traffic is free up to 100 GB per month. Staging and dev with `t3.micro` cost about 13 each before logs, and can be destroyed when unused. A setup with two servers and a load balancer would cost roughly 70.

## What I would improve with more time

1. TLS with a domain, and two servers behind a load balancer for deployments without a gap.
2. Alertmanager, to send alerts to Slack. Now they are only visible in Grafana.
3. Monitoring of the EC2 server itself. Now only its logs leave the server.
4. A permissions boundary for the Terraform role.
5. Tracing with OpenTelemetry and Tempo, once there is more than one service.
6. Renovate, to update the pinned versions automatically.

## Use of AI tools

I used Claude Code for this task. It wrote most of the code and this README following my instructions, and ran the tests, the local stack, the Kubernetes demo and the deploy script tests. I chose Go and the Terraform structure, with tfvars coming from GitHub secrets.
