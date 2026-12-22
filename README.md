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
