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
DB_NAME="${DB_NAME:-hennegram}"
DB_USER="${DB_USER:-hennegram_app}"
BILLING_ACCOUNT="${BILLING_ACCOUNT:-}"

DRY_RUN=false

usage() {
  cat <<EOF
Usage: $(basename "$0") [--dry-run] [-h|--help]

Idempotently bootstrap a shared Cloud SQL PostgreSQL instance, database, and app user.
Re-run with different DB_NAME and DB_USER environment variables to add another app database.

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
  DB_NAME         (default: $DB_NAME)
  DB_USER         (default: $DB_USER)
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

# 5. Database
if [[ "$DRY_RUN" == "true" ]] || ! gcloud_query sql databases describe "$DB_NAME" \
  --instance="$INSTANCE_NAME" \
  --project="$PROJECT_ID" >/dev/null 2>&1; then
  echo "Creating database '$DB_NAME' on '$INSTANCE_NAME'..."
  run gcloud --configuration="$CONFIG" sql databases create "$DB_NAME" \
    --instance="$INSTANCE_NAME" \
    --project="$PROJECT_ID"
else
  echo "Database '$DB_NAME' already exists; skipping."
fi

# 6. User
user_exists=""
if [[ "$DRY_RUN" == "false" ]]; then
  user_exists="$(gcloud_query sql users list \
    --instance="$INSTANCE_NAME" \
    --project="$PROJECT_ID" \
    --filter="name=$DB_USER" \
    --format='value(name)' 2>/dev/null || true)"
fi

if [[ "$DRY_RUN" == "true" ]]; then
  echo "Creating user '$DB_USER' on '$INSTANCE_NAME'..."
  printf '[dry-run] DB_PASSWORD="$(openssl rand -hex 24)"\n'
  run gcloud --configuration="$CONFIG" sql users create "$DB_USER" \
    --instance="$INSTANCE_NAME" \
    --project="$PROJECT_ID" \
    --password='<generated-password>'
elif [[ -z "$user_exists" ]]; then
  echo "Creating user '$DB_USER' on '$INSTANCE_NAME'..."
  DB_PASSWORD="$(openssl rand -hex 24)"
  gcloud_query sql users create "$DB_USER" \
    --instance="$INSTANCE_NAME" \
    --project="$PROJECT_ID" \
    --password="$DB_PASSWORD"
  echo
  echo "Created user '$DB_USER'. Save this password now (it will not be shown again):"
  echo "  DB_PASSWORD=$DB_PASSWORD"
else
  echo "User '$DB_USER' already exists; skipping password generation."
fi

echo
echo "Connection name: ${PROJECT_ID}:${REGION}:${INSTANCE_NAME}"
echo "Database:        ${DB_NAME}"
echo "User:            ${DB_USER}"
