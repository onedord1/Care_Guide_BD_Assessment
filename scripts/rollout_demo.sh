#!/usr/bin/env bash
# Shows a zero-downtime rolling update to a new version, then a rollback.
set -euo pipefail

url=http://app.localhost:8081/
kube() { kubectl --context kind-devops-task -n devops-task "$@"; }
run() {
  echo "\$ kubectl $*"
  kube "$@"
}
version() { curl --silent --show-error --fail "$url" | sed 's/.*"version":"\([^"]*\)".*/\1/'; }

# Send requests without a pause for the whole demo and write down every result.
results=$(mktemp)
while true; do
  curl --silent --output /dev/null --max-time 5 --write-out '%{http_code}\n' "$url" >> "$results" || true
done &
load=$!
trap 'kill "$load" 2>/dev/null || true; rm -f "$results"' EXIT

echo "# Version before: $(version)"
run set image deployment/app app=devops-task-app:1.1.0
run rollout status deployment/app --timeout=120s
sleep 8 # let the old pods finish
echo "# Version after the update: $(version)"
run rollout history deployment/app
run rollout undo deployment/app
run rollout status deployment/app --timeout=120s
sleep 8
echo "# Version after the rollback: $(version)"
kill "$load"
wait "$load" 2>/dev/null || true

failed=$(grep -cv '^200$' "$results" || true)
echo "# Requests sent during the demo: $(wc -l < "$results"), failed: $failed"
((failed == 0))
