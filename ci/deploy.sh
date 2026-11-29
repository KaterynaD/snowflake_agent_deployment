#!/usr/bin/env bash
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

RELEASE_SHA="$(git rev-parse HEAD)"
DBT_VARS="{\"skills_commit\":\"$RELEASE_SHA\"}"

git fetch origin qa main

if ! git merge-base --is-ancestor "$RELEASE_SHA" origin/qa; then
    echo "ERROR: Release commit is not on qa."
    exit 1
fi

if ! git merge-base --is-ancestor origin/main "$RELEASE_SHA"; then
    echo "ERROR: main has diverged from this release."
    exit 1
fi

if [[ "$(git rev-parse origin/main)" == "$RELEASE_SHA" ]]; then
    echo "Release is already on main."
    exit 0
fi

echo "Deploying release: $RELEASE_SHA"

if [[ -f packages.yml || -f dependencies.yml ]]; then
    dbt deps --profiles-dir ci
fi

echo "Starting QA build"

dbt build \
    --target qa \
    --profiles-dir ci \
    --vars "$DBT_VARS"

echo "QA passed. Starting PROD deployment."

git fetch origin main
git merge-base --is-ancestor origin/main "$RELEASE_SHA"

dbt build \
    --target prod \
    --profiles-dir ci \
    --vars "$DBT_VARS"

echo "PROD passed. Promoting the tested QA commit to main."

git push origin "$RELEASE_SHA:refs/heads/main"

echo "Deployment successful: $RELEASE_SHA"