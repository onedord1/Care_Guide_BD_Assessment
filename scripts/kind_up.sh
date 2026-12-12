#!/usr/bin/env bash
# Creates a local kind cluster and deploys the app to it. Safe to run again.
set -euo pipefail
cd "$(dirname "$0")/.."

cluster=devops-task
traefik_chart=43.2.0
metrics_server=v0.9.1

# Always name the cluster, so another cluster in your kubeconfig is never touched.
kube() { kubectl --context "kind-$cluster" "$@"; }

if ! grep -qx "$cluster" <<< "$(kind get clusters 2>/dev/null)"; then
  previous=$(kubectl config current-context 2>/dev/null || true)
  kind create cluster --name "$cluster" --config k8s/kind/cluster.yaml
  # kind switches the current context; switch back to the one you were using.
  if [[ -n "$previous" ]]; then kubectl config use-context "$previous" >/dev/null; fi
fi

# Two versions of the same app, to demonstrate a rolling update.
for version in 1.0.0 1.1.0; do
  docker build --quiet --build-arg VERSION="$version" --tag "devops-task-app:$version" app
  kind load docker-image "devops-task-app:$version" --name "$cluster"
done

# Ingress controller
helm upgrade --install traefik traefik --kube-context "kind-$cluster" \
  --repo https://traefik.github.io/charts --version "$traefik_chart" \
  --namespace traefik --create-namespace --wait \
  --set service.spec.type=NodePort --set ports.web.nodePort=30080

# CPU metrics for the HPA. kind's kubelets use self-signed certificates.
kube apply -f "https://github.com/kubernetes-sigs/metrics-server/releases/download/$metrics_server/components.yaml"
if ! grep -q kubelet-insecure-tls <<< "$(kube -n kube-system get deployment metrics-server -o yaml)"; then
  kube -n kube-system patch deployment metrics-server --type json --patch \
    '[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]'
fi
kube -n kube-system rollout status deployment/metrics-server --timeout=180s

# The Secret manifest is gitignored; create it once with a random value.
if [[ ! -f k8s/secret.yaml ]]; then
  (umask 077 && sed "s/change-me/$(openssl rand -hex 16)/" k8s/secret.yaml.example > k8s/secret.yaml)
fi
# The namespace must exist before the rest.
kube apply -f k8s/namespace.yaml -f k8s/
kube -n devops-task rollout status deployment/app --timeout=180s

# Traefik needs a moment to notice the new pods.
url=http://app.localhost:8081/
curl --silent --show-error --fail --retry 30 --retry-delay 1 --retry-all-errors "$url"
echo "Ready: $url"
