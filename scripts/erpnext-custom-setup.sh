#!/bin/bash
# Usage: scripts/erpnext-custom-setup.sh [--fresh] [--config-only]
#   --fresh        Rebuild base image without Docker cache (forces fresh git clone of all apps)
#   --config-only  Skip image builds, only regenerate the compose file (e.g. after
#                  changing compose/compose.prod-extras.yaml)

# Source the common file
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

FRESH_BUILD=false
CONFIG_ONLY=false
for arg in "$@"; do
  if [ "$arg" = "--fresh" ]; then
    FRESH_BUILD=true
    echo "⚡ --fresh: Base image will be rebuilt without Docker cache."
  fi
  if [ "$arg" = "--config-only" ]; then
    CONFIG_ONLY=true
    echo "⚡ --config-only: Skipping image builds, regenerating compose file only."
  fi
done

# Check if $ERPNEXT_CUSTOM_APPS_JSON_FILE exists
if [ ! -f "$ERPNEXT_CUSTOM_APPS_JSON_FILE" ]; then
  # Copy example apps.json to .configs folder if it doesn't exist
  cp "$FRAPPE_DOCKER_DIR/development/apps-example.json" "$ERPNEXT_CUSTOM_APPS_JSON_FILE"
  echo "Example apps.json has been copied to $ERPNEXT_CUSTOM_APPS_JSON_FILE."
else
  echo "The file $ERPNEXT_CUSTOM_APPS_JSON_FILE already exists. Skipping copy."
fi

# Encode the apps.json file in Base64
APPS_JSON_BASE64=$(base64 -w 0 "$ERPNEXT_CUSTOM_APPS_JSON_FILE")

# Decode the Base64 encoded string to verify it
DECODED_APPS_JSON=$(echo "$APPS_JSON_BASE64" | base64 --decode)

# Output the decoded JSON for verification
echo "Decoded JSON from Base64:"
echo "$DECODED_APPS_JSON"

# Check if ERPNEXT_TARGET_ENV_FILE exists
if [ ! -f "$ERPNEXT_TARGET_ENV_FILE" ]; then
  echo "The file $ERPNEXT_TARGET_ENV_FILE does not exist. Aborting."
  exit 1
fi

# Step 1: Build the backend image
DEPLOY_KEY_FILE="${CONFIGS_DIR}/deploy_key"
if [ ! -f "$DEPLOY_KEY_FILE" ]; then
  echo "Deploy key not found at $DEPLOY_KEY_FILE. Aborting."
  exit 1
fi

if [ "$CONFIG_ONLY" = false ]; then

echo "Building the backend image..."
NO_CACHE_FLAG=""
if [ "$FRESH_BUILD" = true ]; then
  NO_CACHE_FLAG="--no-cache"
  echo "  (--no-cache active: rebuilding all layers from scratch)"
fi
DOCKER_BUILDKIT=1 docker build \
  $NO_CACHE_FLAG \
  --build-arg=APPS_JSON_BASE64=$APPS_JSON_BASE64 \
  --build-arg=FRAPPE_BRANCH=${FRAPPE_BRANCH:?No FRAPPE_BRANCH set in .env} \
  --secret id=deploy_key,src=$DEPLOY_KEY_FILE \
  --tag=base:$ERPNEXT_CUSTOM_TAG \
  --tag=base:latest \
  --file=$FRAPPE_DOCKER_DIR/images/layered/Containerfile \
  $FRAPPE_DOCKER_DIR

if [ $? -ne 0 ]; then
  echo "Failed to build the backend image. Aborting."
  exit 1
fi
echo "Backend image has been successfully built."

# Step 2: Build your custom image that extends backend
echo "Building the custom image..."
docker build \
  --build-arg=APPS_JSON_BASE64=$APPS_JSON_BASE64 \
  --build-arg=CACHEBUST=$(date +%s) \
  --tag=$ERPNEXT_CUSTOM_IMAGE:$ERPNEXT_CUSTOM_TAG \
  --file=images/layered/Dockerfile \
  $FRAPPE_DOCKER_DIR

if [ $? -ne 0 ]; then
  echo "Failed to build the custom image. Aborting."
  exit 1
fi
echo "Custom image has been successfully built."

fi  # CONFIG_ONLY

# Step 3: Export environment variables
export CUSTOM_IMAGE=$ERPNEXT_CUSTOM_IMAGE
export CUSTOM_TAG=$ERPNEXT_CUSTOM_TAG
export PULL_POLICY='never'

# Step 4: Generate Docker Compose configuration
# compose/compose.prod-extras.yaml: wkhtmltopdf host-gateway alias + maintenance
# errors-middleware wiring (see comments in that file)
# compose/compose.flow.yaml: Frappe Flow server as its own supervised service
docker compose --project-name erpnext --env-file .env --env-file $ERPNEXT_TARGET_ENV_FILE \
  -f $FRAPPE_DOCKER_DIR/compose.yaml \
  -f $FRAPPE_DOCKER_DIR/overrides/compose.redis.yaml \
  -f $FRAPPE_DOCKER_DIR/overrides/compose.multi-bench.yaml \
  -f $FRAPPE_DOCKER_DIR/overrides/compose.multi-bench-ssl.yaml \
  -f compose/compose.prod-extras.yaml \
  -f compose/compose.flow.yaml \
  -f compose/compose.mariadb-client.yaml config > $ERPNEXT_CUSTOM_TARGET_YAML_FILE

# Step 5: Unset environment variables
unset CUSTOM_IMAGE
unset CUSTOM_TAG
unset PULL_POLICY

# Step 6: Output success message
if [ $? -eq 0 ]; then
    echo "Docker Compose configuration has been successfully created and written to $ERPNEXT_CUSTOM_TARGET_YAML_FILE."
else
    echo "There was a problem creating the Docker Compose configuration."
    exit 1
fi