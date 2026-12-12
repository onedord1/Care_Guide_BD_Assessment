#!/usr/bin/env bash
# Runs on the server: deploy_app.sh <image:tag>
# Starts the image, tests /health, and goes back to the previous image if it fails.
set -euo pipefail

image=${1:?usage: deploy_app.sh <image:tag>}
# APP_PORT, APP_ENV, LOG_LEVEL, LOG_GROUP and AWS_REGION, written by user data
# shellcheck source=/dev/null
source "${DEPLOY_CONFIG:-/etc/deploy_app.env}"

start() {
  docker rm --force app >/dev/null 2>&1 || true
  docker run --detach --name app --restart unless-stopped \
    --publish "$APP_PORT:8080" \
    --env APP_ENV="$APP_ENV" --env LOG_LEVEL="$LOG_LEVEL" \
    --read-only --cap-drop ALL --security-opt no-new-privileges \
    --memory 256m --cpus 1 \
    --log-driver "${LOG_DRIVER:-awslogs}" "${log_options[@]}" \
    "$1" >/dev/null
}

healthy() {
  curl --silent --show-error --fail --output /dev/null --max-time 3 \
    --retry 10 --retry-delay 2 --retry-all-errors "http://127.0.0.1:$APP_PORT/health"
}

log_options=()
if [[ "${LOG_DRIVER:-awslogs}" == awslogs ]]; then
  log_options=(--log-opt "awslogs-region=$AWS_REGION" --log-opt "awslogs-group=$LOG_GROUP")
fi

previous=$(docker inspect --format '{{.Config.Image}}' app 2>/dev/null || true)
docker pull --quiet "$image" # fails here, before anything is stopped, if the tag is wrong

if start "$image" && healthy; then
  docker image prune --all --force --filter "until=168h" >/dev/null
  echo "Deployed $image"
  exit 0
fi

echo "Smoke test failed for $image" >&2
docker logs --tail 20 app >&2 || true
if [[ -n "$previous" ]]; then
  echo "Rolling back to $previous" >&2
  start "$previous"
  healthy
  echo "Rolled back to $previous" >&2
fi
exit 1
