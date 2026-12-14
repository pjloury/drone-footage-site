#!/usr/bin/env bash
# Upload catalog.json (the cloud source-of-truth for all video metadata:
# captions, category, map coordinates) to R2, served at
# https://videos.pjloury.com/catalog.json.
#
# Short cache (max-age=300) so newly-added videos/metadata appear in every
# client within a few minutes. The videos themselves stay immutable-cached.
#
# Run:  ./tools/upload_catalog.sh
set -euo pipefail
cd "$(dirname "$0")/.."

ENDPOINT="https://73fc4c58d8b8e9d05a8410bde37ff80d.r2.cloudflarestorage.com"
PROFILE="r2"

# Refuses to upload broken captions (e.g. a literal "\u02bb" instead of ʻ).
python3 tools/check_catalog.py catalog.json

aws s3 cp catalog.json "s3://drone-footage/catalog.json" \
    --profile "$PROFILE" --endpoint-url "$ENDPOINT" \
    --content-type "application/json" \
    --cache-control "public, max-age=300"

# Confirm R2 now serves exactly these bytes (bypassing the 5-min cache).
if curl -sf "https://videos.pjloury.com/catalog.json?v=$(date +%s)" | cmp -s - catalog.json; then
  echo "✅  Uploaded and verified: https://videos.pjloury.com/catalog.json"
else
  echo "⚠️  Uploaded, but the live catalog doesn't match local yet (CDN cache?) — re-check in a few minutes" >&2
fi
