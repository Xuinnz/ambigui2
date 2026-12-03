#!/usr/bin/env bash
# Builds the current commit with Docker, pushes it to Artifact Registry and
# deploys it to Cloud Run. Run deploy/setup.sh once before the first deploy.
set -euo pipefail

PROJECT="${PROJECT:-$(gcloud config get-value project 2>/dev/null)}"
REGION="${REGION:-asia-southeast1}"
REPO="${REPO:-ambigui2}"
SERVICE="${SERVICE:-ambigui2}"

cd "$(dirname "$0")/.."
if [[ -n "$(git status --porcelain)" ]]; then
  echo "warning: uncommitted changes are included in this build" >&2
fi
TAG="$(git rev-parse --short HEAD)"
IMAGE="$REGION-docker.pkg.dev/$PROJECT/$REPO/web:$TAG"

# Lets docker push authenticate to Artifact Registry with your gcloud login.
gcloud auth configure-docker "$REGION-docker.pkg.dev" --quiet
docker build --platform linux/amd64 -t "$IMAGE" .
docker push "$IMAGE"

# Static files only: one small gen1 instance handles plenty of players, and
# max-instances caps what a traffic spike can cost.
gcloud run deploy "$SERVICE" \
  --project "$PROJECT" --region "$REGION" --image "$IMAGE" \
  --allow-unauthenticated --port 8080 \
  --execution-environment gen1 --cpu 1 --memory 128Mi \
  --concurrency 250 --min-instances 0 --max-instances 2 --timeout 30s

gcloud run services describe "$SERVICE" --project "$PROJECT" --region "$REGION" --format 'value(status.url)'
