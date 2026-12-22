# infra

Personal GCP infrastructure bootstrap scripts.

## Auth Setup

Create an isolated `personal` `gcloud` configuration so personal resources stay separate from any default CLI profile:

```bash
gcloud config configurations create personal
gcloud --configuration=personal auth login
```

Verify available billing accounts if you want the bootstrap script to link billing automatically:

```bash
gcloud --configuration=personal billing accounts list
```

## Shared Cloud SQL Bootstrap

`scripts/bootstrap_shared_db.sh` idempotently provisions a shared PostgreSQL 16 instance (`ljhenne-shared-pg`) in project `ljhenne-db` (`us-central1`) along with an application database and user.

Preview commands without mutating GCP:

```bash
./scripts/bootstrap_shared_db.sh --dry-run
```

Run for the default `hennegram` database and user:

```bash
BILLING_ACCOUNT="<BILLING_ACCOUNT_ID>" ./scripts/bootstrap_shared_db.sh
```

`BILLING_ACCOUNT` is only needed on the first run if billing is not yet linked to `ljhenne-db`. A random password (`openssl rand -hex 24`) is generated and printed only when creating a new user; re-running leaves existing users untouched.

### Cost Floor (~$8.57/mo)

The default instance configuration targets the lowest steady-state Cloud SQL cost in `us-central1`:

- `db-f1-micro` (Enterprise edition, zonal): ~$7.67/mo
- `10GB` HDD storage (`--no-storage-auto-increase`): ~$0.90/mo
- Automated backups omitted by default

Total baseline: **~$8.57/mo** (excluding egress or optional add-ons).

### Adding Future App Databases

Re-run the same script with new `DB_NAME` and `DB_USER` values. Existing project, API, and instance checks will be skipped and only the new database and user will be created:

```bash
DB_NAME=myapp DB_USER=myapp_app ./scripts/bootstrap_shared_db.sh
```

## Cloud Run App Deploy

`scripts/deploy_cloud_run_app.sh` idempotently deploys a Cloud Run service from local source and wires it to the shared Cloud SQL instance across projects via Secret Manager (`DATABASE_URL`).

Preview commands without mutating GCP:

```bash
./scripts/deploy_cloud_run_app.sh --dry-run
```

Deploy the default `hennegram` service:

```bash
./scripts/deploy_cloud_run_app.sh
```

On the first run (when the secret has no enabled version), the script prompts silently for the database password and writes the Cloud SQL Unix-socket `DATABASE_URL` directly into Secret Manager. Re-runs skip existing APIs, service account, IAM bindings, and secret versions, and deploy the latest source with `--min-instances=0`, `--max-instances=1`, and `--memory=512Mi`.

Deploy another app by overriding environment variables:

```bash
APP_PROJECT=myapp SERVICE_NAME=myapp APP_SOURCE="$HOME/Git/github.com/ljhenne/myapp" \
  DB_NAME=myapp DB_USER=myapp_app SECRET_NAME=myapp-database-url \
  ./scripts/deploy_cloud_run_app.sh
```
