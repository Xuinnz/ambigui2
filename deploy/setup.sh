#!/usr/bin/env bash
# One-time GCP setup for hosting the browser build on Cloud Run.
# Safe to re-run: every step skips work that is already done.
set -euo pipefail

PROJECT="${PROJECT:-$(gcloud config get-value project 2>/dev/null)}"
REGION="${REGION:-asia-southeast1}"
REPO="${REPO:-ambigui2}"

echo "project=$PROJECT region=$REGION repo=$REPO"

gcloud services enable run.googleapis.com artifactregistry.googleapis.com cloudbuild.googleapis.com \
  --project "$PROJECT"

if ! gcloud artifacts repositories describe "$REPO" --location "$REGION" --project "$PROJECT" >/dev/null 2>&1; then
  gcloud artifacts repositories create "$REPO" \
    --repository-format docker --location "$REGION" --project "$PROJECT" \
    --description "ambigui2 web images"
fi

# Keep the 5 newest images and delete the rest, so storage stays inside the free tier.
cat > /tmp/ambigui2-cleanup-policy.json <<'JSON'
[
  {"name": "keep-recent", "action": {"type": "Keep"}, "mostRecentVersions": {"keepCount": 5}},
  {"name": "delete-old", "action": {"type": "Delete"}, "condition": {"tagState": "any", "olderThan": "1d"}}
]
JSON
gcloud artifacts repositories set-cleanup-policies "$REPO" \
  --location "$REGION" --project "$PROJECT" \
  --policy /tmp/ambigui2-cleanup-policy.json --no-dry-run
