#!/usr/bin/env bash
set -euo pipefail

CONFIG="${CONFIG:-personal}"
APP_PROJECT="${APP_PROJECT:-hennegram}"
SERVICE_NAME="${SERVICE_NAME:-hennegram}"
APP_SOURCE="${APP_SOURCE:-$HOME/Git/github.com/ljhenne/hennegram}"
DB_PROJECT="${DB_PROJECT:-ljhenne-db}"
DB_INSTANCE="${DB_INSTANCE:-ljhenne-shared-pg}"
REGION="${REGION:-us-central1}"
DB_NAME="${DB_NAME:-hennegram}"
DB_USER="${DB_USER:-hennegram_app}"
DB_SCHEME="${DB_SCHEME:-postgresql+psycopg}"
SECRET_NAME="${SECRET_NAME:-hennegram-database-url}"
MAX_INSTANCES="${MAX_INSTANCES:-1}"
MEMORY="${MEMORY:-512Mi}"

SA_NAME="${SERVICE_NAME}-runner"
SA_EMAIL="${SA_NAME}@${APP_PROJECT}.iam.gserviceaccount.com"
CONNECTION_NAME="${DB_PROJECT}:${REGION}:${DB_INSTANCE}"

REQUIRED_APIS=(
  run.googleapis.com
  cloudbuild.googleapis.com
  artifactregistry.googleapis.com
  secretmanager.googleapis.com
  sqladmin.googleapis.com
)

DRY_RUN=false

usage() {
  cat <<EOF
Usage: $(basename "$0") [--dry-run] [-h|--help]

Idempotently deploy a Cloud Run service from local source and wire it to a
cross-project Cloud SQL PostgreSQL database via Secret Manager.

Options:
  --dry-run   Print gcloud commands without querying or mutating GCP
  -h, --help  Show this help message

Environment overrides:
  CONFIG         (default: $CONFIG)
  APP_PROJECT    (default: $APP_PROJECT)
  SERVICE_NAME   (default: $SERVICE_NAME)
  APP_SOURCE     (default: $APP_SOURCE)
  DB_PROJECT     (default: $DB_PROJECT)
  DB_INSTANCE    (default: $DB_INSTANCE)
  REGION         (default: $REGION)
  DB_NAME        (default: $DB_NAME)
  DB_USER        (default: $DB_USER)
  DB_SCHEME      (default: $DB_SCHEME)
  SECRET_NAME    (default: $SECRET_NAME)
  MAX_INSTANCES  (default: $MAX_INSTANCES)
  MEMORY         (default: $MEMORY)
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
  if [[ ! -d "$APP_SOURCE" ]]; then
    echo "Error: APP_SOURCE directory not found: $APP_SOURCE" >&2
    exit 1
  fi
fi

# 1. Enable required APIs on APP_PROJECT
if [[ "$DRY_RUN" == "true" ]]; then
  echo "Enabling required APIs on '$APP_PROJECT'..."
  run gcloud --configuration="$CONFIG" services enable "${REQUIRED_APIS[@]}" \
    --project="$APP_PROJECT"
else
  enabled_apis="$(gcloud_query services list --enabled \
    --project="$APP_PROJECT" \
    --format='value(config.name)' 2>/dev/null || true)"
  missing_apis=()
  for api in "${REQUIRED_APIS[@]}"; do
    if ! printf '%s\n' "$enabled_apis" | grep -Fxq "$api"; then
      missing_apis+=("$api")
    fi
  done
  if [[ ${#missing_apis[@]} -gt 0 ]]; then
    echo "Enabling APIs on '$APP_PROJECT': ${missing_apis[*]}..."
    run gcloud --configuration="$CONFIG" services enable "${missing_apis[@]}" \
      --project="$APP_PROJECT"
  else
    echo "Required APIs already enabled on '$APP_PROJECT'; skipping."
  fi
fi

# 2. Runner service account on APP_PROJECT
if [[ "$DRY_RUN" == "true" ]] || ! gcloud_query iam service-accounts describe "$SA_EMAIL" \
  --project="$APP_PROJECT" >/dev/null 2>&1; then
  echo "Creating service account '$SA_EMAIL'..."
  run gcloud --configuration="$CONFIG" iam service-accounts create "$SA_NAME" \
    --project="$APP_PROJECT" \
    --display-name="${SERVICE_NAME} Cloud Run runner"
else
  echo "Service account '$SA_EMAIL' already exists; skipping."
fi

# 3. Grant roles/cloudsql.client on DB_PROJECT
cloudsql_binding=""
if [[ "$DRY_RUN" == "false" ]]; then
  cloudsql_binding="$(gcloud_query projects get-iam-policy "$DB_PROJECT" \
    --flatten='bindings[].members' \
    --filter="bindings.role:roles/cloudsql.client AND bindings.members:serviceAccount:${SA_EMAIL}" \
    --format='value(bindings.members)' 2>/dev/null || true)"
fi
if [[ "$DRY_RUN" == "true" ]] || [[ -z "$cloudsql_binding" ]]; then
  echo "Granting roles/cloudsql.client to '$SA_EMAIL' on '$DB_PROJECT'..."
  run gcloud --configuration="$CONFIG" projects add-iam-policy-binding "$DB_PROJECT" \
    --member="serviceAccount:${SA_EMAIL}" \
    --role=roles/cloudsql.client \
    --condition=None \
    --quiet
else
  echo "Service account '$SA_EMAIL' already has roles/cloudsql.client on '$DB_PROJECT'; skipping."
fi

# 4. Secret Manager secret for DATABASE_URL
if [[ "$DRY_RUN" == "true" ]] || ! gcloud_query secrets describe "$SECRET_NAME" \
  --project="$APP_PROJECT" >/dev/null 2>&1; then
  echo "Creating secret '$SECRET_NAME' in '$APP_PROJECT'..."
  run gcloud --configuration="$CONFIG" secrets create "$SECRET_NAME" \
    --project="$APP_PROJECT" \
    --replication-policy=automatic
else
  echo "Secret '$SECRET_NAME' already exists; skipping creation."
fi

secret_version=""
if [[ "$DRY_RUN" == "false" ]]; then
  secret_version="$(gcloud_query secrets versions list "$SECRET_NAME" \
    --project="$APP_PROJECT" \
    --filter='state=ENABLED' \
    --format='value(name)' \
    --limit=1 2>/dev/null || true)"
fi

if [[ "$DRY_RUN" == "true" ]]; then
  echo "Prompting silently for DB password and adding secret version to '$SECRET_NAME'..."
  printf '[dry-run] read -rsp "Enter DB password for %s: " DB_PASS (rejects empty or %%)\n' "$DB_USER"
  printf '[dry-run] printf '\''%%s'\'' "%s://%s:<redacted>@/%s?host=/cloudsql/%s" | ' \
    "$DB_SCHEME" "$DB_USER" "$DB_NAME" "$CONNECTION_NAME"
  printf 'gcloud --configuration=%q secrets versions add %q --project=%q --data-file=-\n' \
    "$CONFIG" "$SECRET_NAME" "$APP_PROJECT"
elif [[ -z "$secret_version" ]]; then
  read -rsp "Enter DB password for ${DB_USER}: " DB_PASS
  echo
  if [[ -z "$DB_PASS" ]]; then
    echo "Error: DB password cannot be empty." >&2
    exit 1
  fi
  if [[ "$DB_PASS" == *"%"* ]]; then
    echo "Error: DB password must not contain '%' (invalid in unencoded connection URL)." >&2
    exit 1
  fi
  DATABASE_URL="${DB_SCHEME}://${DB_USER}:${DB_PASS}@/${DB_NAME}?host=/cloudsql/${CONNECTION_NAME}"
  echo "Adding secret version to '$SECRET_NAME'..."
  printf '%s' "$DATABASE_URL" | gcloud_query secrets versions add "$SECRET_NAME" \
    --project="$APP_PROJECT" \
    --data-file=- >/dev/null
  unset DB_PASS DATABASE_URL
else
  echo "Secret '$SECRET_NAME' already has an enabled version; skipping."
fi

# 5. Grant roles/secretmanager.secretAccessor on SECRET_NAME
secret_binding=""
if [[ "$DRY_RUN" == "false" ]]; then
  secret_binding="$(gcloud_query secrets get-iam-policy "$SECRET_NAME" \
    --project="$APP_PROJECT" \
    --flatten='bindings[].members' \
    --filter="bindings.role:roles/secretmanager.secretAccessor AND bindings.members:serviceAccount:${SA_EMAIL}" \
    --format='value(bindings.members)' 2>/dev/null || true)"
fi
if [[ "$DRY_RUN" == "true" ]] || [[ -z "$secret_binding" ]]; then
  echo "Granting roles/secretmanager.secretAccessor on '$SECRET_NAME' to '$SA_EMAIL'..."
  run gcloud --configuration="$CONFIG" secrets add-iam-policy-binding "$SECRET_NAME" \
    --project="$APP_PROJECT" \
    --member="serviceAccount:${SA_EMAIL}" \
    --role=roles/secretmanager.secretAccessor \
    --condition=None \
    --quiet
else
  echo "Service account '$SA_EMAIL' already has roles/secretmanager.secretAccessor on '$SECRET_NAME'; skipping."
fi

# 6. Deploy Cloud Run service from source
echo "Deploying Cloud Run service '$SERVICE_NAME' to '$APP_PROJECT' ($REGION)..."
run gcloud --configuration="$CONFIG" run deploy "$SERVICE_NAME" \
  --project="$APP_PROJECT" \
  --region="$REGION" \
  --source="$APP_SOURCE" \
  --service-account="$SA_EMAIL" \
  --add-cloudsql-instances="$CONNECTION_NAME" \
  --set-secrets="DATABASE_URL=${SECRET_NAME}:latest" \
  --min-instances=0 \
  --max-instances="$MAX_INSTANCES" \
  --memory="$MEMORY" \
  --allow-unauthenticated

echo
echo "Service:         ${SERVICE_NAME} (${APP_PROJECT}, ${REGION})"
echo "Service account: ${SA_EMAIL}"
echo "Cloud SQL:       ${CONNECTION_NAME}"
echo "Secret:          ${SECRET_NAME}"
