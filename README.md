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

`scripts/bootstrap_shared_db.sh` idempotently provisions and verifies the shared PostgreSQL 16 instance (`ljhenne-shared-pg`) in project `ljhenne-db` (`us-central1`) and enables `sqladmin.googleapis.com`.

Preview commands without mutating GCP:

```bash
./scripts/bootstrap_shared_db.sh --dry-run
```

Run to create or verify the shared instance:

```bash
BILLING_ACCOUNT="<BILLING_ACCOUNT_ID>" ./scripts/bootstrap_shared_db.sh
```

`BILLING_ACCOUNT` is only needed on the first run if billing is not yet linked to `ljhenne-db`.

### Cost Floor (~$8.57/mo)

The default instance configuration targets the lowest steady-state Cloud SQL cost in `us-central1`:

- `db-f1-micro` (Enterprise edition, zonal): ~$7.67/mo
- `10GB` HDD storage (`--no-storage-auto-increase`): ~$0.90/mo
- Automated backups omitted by default

Total baseline: **~$8.57/mo** (excluding egress or optional add-ons).

## Per-App Ownership

This repository strictly manages the shared Cloud SQL instance (`ljhenne-db:us-central1:ljhenne-shared-pg`). Each application repository (for example, `hennegram`) owns its own:

- Logical database on the shared instance
- Application database role/user and password
- Secret Manager secret (e.g., `DATABASE_URL`)
- Cloud Run service account, IAM bindings, and deployment scripts
