#!/usr/bin/env bash
set -euo pipefail

CONFIG="${CONFIG:-personal}"
PROJECT_ID="${PROJECT_ID:-ljhenne-db}"
INSTANCE_NAME="${INSTANCE_NAME:-ljhenne-shared-pg}"
REGION="${REGION:-us-central1}"
DB_VERSION="${DB_VERSION:-POSTGRES_16}"
TIER="${TIER:-db-f1-micro}"
STORAGE_TYPE="${STORAGE_TYPE:-HDD}"
STORAGE_SIZE="${STORAGE_SIZE:-10GB}"
BILLING_ACCOUNT="${BILLING_ACCOUNT:-}"

DRY_RUN=false

usage() {
  cat <<EOF
Usage: $(basename "$0") [--dry-run] [-h|--help]

Idempotently bootstrap the shared Cloud SQL PostgreSQL instance.
Per-app databases, roles, and Cloud Run deploys belong in each app repo.

Options:
  --dry-run   Print gcloud commands without querying or mutating GCP
  -h, --help  Show this help message

Environment overrides:
  CONFIG          (default: $CONFIG)
  PROJECT_ID      (default: $PROJECT_ID)
  INSTANCE_NAME   (default: $INSTANCE_NAME)
  REGION          (default: $REGION)
  DB_VERSION      (default: $DB_VERSION)
  TIER            (default: $TIER)
  STORAGE_TYPE    (default: $STORAGE_TYPE)
  STORAGE_SIZE    (default: $STORAGE_SIZE)
  BILLING_ACCOUNT (optional; linked if provided and billing is not yet enabled)
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Error: unknown argument: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

run() {
  if [[ "$DRY_RUN" == "true" ]]; then
    printf '[dry-run]'
    printf ' %q' "$@"
    printf '\n'
  else
    "$@"
  fi
}

gcloud_query() {
  gcloud --configuration="$CONFIG" "$@"
}

if [[ "$DRY_RUN" == "false" ]]; then
  if ! command -v gcloud >/dev/null 2>&1; then
    echo "Error: gcloud CLI is not installed." >&2
    exit 1
  fi
  if ! gcloud config configurations describe "$CONFIG" >/dev/null 2>&1; then
    echo "Error: gcloud configuration '$CONFIG' not found. See README.md for auth setup." >&2
    exit 1
  fi
fi

# 1. Project
if [[ "$DRY_RUN" == "true" ]] || ! gcloud_query projects describe "$PROJECT_ID" >/dev/null 2>&1; then
  echo "Creating project '$PROJECT_ID'..."
  run gcloud --configuration="$CONFIG" projects create "$PROJECT_ID"
else
  echo "Project '$PROJECT_ID' already exists; skipping."
fi

# 2. Billing (optional link if BILLING_ACCOUNT is provided)
if [[ -n "$BILLING_ACCOUNT" ]]; then
  billing_enabled=""
  if [[ "$DRY_RUN" == "false" ]]; then
    billing_enabled="$(gcloud_query billing projects describe "$PROJECT_ID" --format='value(billingEnabled)' 2>/dev/null || true)"
  fi
  if [[ "$DRY_RUN" == "true" ]] || [[ "$billing_enabled" != "True" ]]; then
    echo "Linking billing account '$BILLING_ACCOUNT' to '$PROJECT_ID'..."
    run gcloud --configuration="$CONFIG" billing projects link "$PROJECT_ID" \
      --billing-account="$BILLING_ACCOUNT"
  else
    echo "Billing already enabled on '$PROJECT_ID'; skipping."
  fi
fi

# 3. Cloud SQL Admin API
api_enabled=""
if [[ "$DRY_RUN" == "false" ]]; then
  api_enabled="$(gcloud_query services list --enabled \
    --project="$PROJECT_ID" \
    --filter='config.name:sqladmin.googleapis.com' \
    --format='value(config.name)' 2>/dev/null || true)"
fi
if [[ "$DRY_RUN" == "true" ]] || [[ -z "$api_enabled" ]]; then
  echo "Enabling sqladmin.googleapis.com on '$PROJECT_ID'..."
  run gcloud --configuration="$CONFIG" services enable sqladmin.googleapis.com \
    --project="$PROJECT_ID"
else
  echo "API sqladmin.googleapis.com already enabled; skipping."
fi

# 4. Cloud SQL instance
if [[ "$DRY_RUN" == "true" ]] || ! gcloud_query sql instances describe "$INSTANCE_NAME" --project="$PROJECT_ID" >/dev/null 2>&1; then
  echo "Creating Cloud SQL instance '$INSTANCE_NAME' ($DB_VERSION, $TIER, $STORAGE_SIZE $STORAGE_TYPE in $REGION)..."
  run gcloud --configuration="$CONFIG" sql instances create "$INSTANCE_NAME" \
    --project="$PROJECT_ID" \
    --database-version="$DB_VERSION" \
    --edition=ENTERPRISE \
    --tier="$TIER" \
    --region="$REGION" \
    --availability-type=zonal \
    --storage-type="$STORAGE_TYPE" \
    --storage-size="$STORAGE_SIZE" \
    --no-storage-auto-increase
else
  echo "Cloud SQL instance '$INSTANCE_NAME' already exists; skipping."
fi

echo
echo "Connection name: ${PROJECT_ID}:${REGION}:${INSTANCE_NAME}"
