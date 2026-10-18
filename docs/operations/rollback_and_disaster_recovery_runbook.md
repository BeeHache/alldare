# Master Rollback & Disaster Recovery Runbook

## 1. Executive Summary & Recovery Objectives
This runbook defines the operational response, escalation paths, and automated procedures for rolling back defects, recovering from data regressions, and restoring platform operations following an incident.

### Target Recovery Objectives
* **Recovery Time Objective (RTO):**
  - **Tier 1 (Feature Flag Kill-Switch):** **< 1 minute** (zero downtime)
  - **Tier 2 (Service Container Rollback):** **< 5 minutes**
  - **Tier 3 (Git Trunk Revert):** **< 10 minutes**
  - **Tier 4 (Database PITR / Restore):** **< 15 minutes**
  - **Tier 5 (Full Catastrophic Rebuild):** **< 30 minutes**
* **Recovery Point Objective (RPO):**
  - **Relational Data:** **< 5 minutes** (continuous WAL archiving on DO Managed Postgres)
  - **Object Storage (Media):** **0 minutes** (immutable content-addressed S3 storage)
  - **Cache & Ephemeral Data:** **0 minutes** (rebuilt on startup)

```mermaid
flowchart TD
    Incident[⚠️ Production Incident Detected] --> SeverityCheck{Incident Type & Severity}

    SeverityCheck -->|Bug in New Feature| Tier1["Tier 1: Feature Flag Kill-Switch<br/>(RTO: < 1 min, Zero Downtime)"]
    SeverityCheck -->|Service Crash / 5xx Spike| Tier2["Tier 2: Container Image Rollback<br/>(RTO: < 5 min, Single Service Swap)"]
    SeverityCheck -->|Trunk Regression on master| Tier3["Tier 3: Git Trunk Revert<br/>(RTO: < 10 min, git revert + CI build)"]
    SeverityCheck -->|Data Corruption / Bad Migration| Tier4["Tier 4: Database Snapshot Restore<br/>(RTO: < 15 min, PITR or restore-db.sh)"]
    SeverityCheck -->|Hardware / Droplet Failure| Tier5["Tier 5: Complete Node Rebuild<br/>(RTO: < 30 min, Provisioning Runbook)"]

    Tier1 --> Recovered[✅ Incident Mitigated]
    Tier2 --> Recovered
    Tier3 --> Recovered
    Tier4 --> Recovered
    Tier5 --> Recovered
```

---

## 2. Incident Classification & Severity Matrix

| Severity | Definition | Alert Channel | Initial Rollback Action | Target RTO |
| :--- | :--- | :--- | :--- | :--- |
| **Sev-1 (Critical)** | Core outage (Gateway down, Auth down, DB pool exhausted, complete payment failure). | Slack `#alerts-critical` + Emergency Twilio SMS | Tier 2 Container Rollback or Tier 4 DB Restore | **< 15 min** |
| **Sev-2 (Major)** | Degraded functionality (Single feature broken, elevated 5xx on non-critical service, push notifications delayed). | Slack `#alerts-critical` | Tier 1 Feature Flag Kill-Switch or Tier 2 Container Rollback | **< 30 min** |
| **Sev-3 (Minor)** | Non-blocking bug (UI visual defect, minor analytics mismatch). | Slack `#alerts-warnings` | Tier 3 Trunk Revert or Fix-Forward PR | **< 2 hours** |

---

## 3. Tiered Rollback Procedures

### Tier 1: Feature Flag Kill-Switch (RTO < 1 min)
*When to use:* A newly enabled feature causes client errors or backend strain.
* **Procedure:**
  1. Access the Unleash Admin Control Plane (`http://alldare-unleash:4242` or via Tailscale admin proxy).
  2. Locate the active toggle (e.g., `feature.new_checkout_flow` or `feature.creator_analytics_v2`).
  3. Toggle the switch to **Disabled** in the Production environment.
  4. Backend instances (`alldare-api` and microservices) pick up the toggle change within 5–10 seconds via SSE / polling.
  5. Angular clients adapt instantly via `@if (flags.isEnabled(...))`.
* **Zero Downtime:** No container restarts, rebuilds, or redeployments needed.

---

### Tier 2: Microservice Container Image Rollback (RTO < 5 min)
*When to use:* A specific microservice container fails health checks, crashes, or produces 5xx errors after deployment.
* **Procedure:**
  1. SSH into Droplet A:
     ```bash
     ssh root@<DROPLET_A_IP>
     ```
  2. Execute the rollback helper with the previous known-good commit SHA or image tag:
     ```bash
     cd /opt/alldare/alldare-infrastructure/scripts
     ./rollback-service.sh <service_name> <previous_image_tag>
     ```
     *Example (rolling back alldare-auth):*
     ```bash
     ./rollback-service.sh auth sha-9864867
     ```
  3. Verify service health:
     ```bash
     docker compose -f /opt/alldare/alldare-infrastructure/droplet-a-core/docker-compose.prod.yml ps <service_name>
     curl -f http://127.0.0.1:80/health
     ```

---

### Tier 3: Git Trunk Revert (RTO < 10 min)
*When to use:* A merged PR on `master` breaks integration tests or causes an unflagged regression.
* **Procedure:**
  1. Identify the offending commit SHA on `master`:
     ```bash
     git log -n 5 --oneline
     ```
  2. Create an inverse revert commit:
     ```bash
     git checkout master
     git pull origin master
     git revert <bad_commit_sha> -m 1
     git push origin master
     ```
  3. Automated CI builds the revert, packages container images, and deploys the clean trunk state.

---

### Tier 4: Database Snapshot & Point-in-Time Recovery (RTO < 15 min)
*When to use:* Data corruption, accidental table deletion, or a destructive Flyway schema migration.

#### Option A: DigitalOcean Managed PostgreSQL PITR (Recommended for Cloud)
1. In the DigitalOcean Cloud Console, navigate to **Databases** $\rightarrow$ `alldare-postgres-prod`.
2. Click **Actions** $\rightarrow$ **Restore from backup**.
3. Select **Point in Time** and specify the timestamp immediately preceding the incident (e.g. `14:32:00 UTC`).
4. Enter the temporary restored cluster name (`alldare-postgres-pitr`).
5. Once provisioned, point Droplet A's `.env.prod` connection string to the restored VPC endpoint.

#### Option B: Fast Snapshot Restore via `restore-db.sh` (Staging / Local Drills)
1. Locate the pre-migration snapshot created by [`backup-db.sh`](file:///home/ben/Projects/alldare/alldare-infrastructure/scripts/backup-db.sh):
   ```bash
   ls -la /opt/alldare/alldare-infrastructure/backups/
   ```
2. Execute the restore script:
   ```bash
   cd /opt/alldare/alldare-infrastructure/scripts
   ./restore-db.sh ../backups/backup_alldare_auth_20261018_120000.sql alldare_auth
   ```
   *The script automatically terminates client connections, recreates schemas, and verifies row counts.*

---

### Tier 5: Complete Node Disaster Recovery (RTO < 30 min)
*When to use:* Catastrophic Droplet A hardware failure, hypervisor destruction, or host compromise.
* **Procedure:**
  1. Refer to the [Master Production Cloud Provisioning Runbook](file:///home/ben/Projects/alldare/docs/infrastructure/production_cloud_provisioning_and_deployment_plan.md).
  2. Spin up a replacement Droplet A (`s-4vcpu-8gb`) in `nyc3` attached to `alldare-vpc-nyc3`.
  3. Run `sync-cloudflare-ufw.sh` to enforce edge shielding.
  4. Mount existing secrets, keys, and DigitalOcean Managed Postgres connection strings.
  5. Launch the compose stack (`docker compose -f docker-compose.prod.yml up -d`).
  6. Update Cloudflare DNS `A` record to point `alldare.online` to the new Droplet IP.
  7. Run [`scripts/smoke-test-phase0.sh`](file:///home/ben/Projects/alldare/scripts/smoke-test-phase0.sh) to certify operational recovery.

---

## 4. Flyway Database Forward-Compatibility & Destructive Safety Standards

### Expand / Contract Pattern (Zero-Downtime Code Rollbacks)
To prevent database migrations from blocking service rollbacks, all schema changes **must** adhere to the **Expand/Contract Pattern**:
1. **Never rename or drop columns in the same release that updates code.**
2. **Phase 1 (Expand):** Add new column as `NULLABLE` (or with safe default). Deploy service that writes to both old and new columns.
3. **Phase 2 (Migrate):** Backfill historical data asynchronously.
4. **Phase 3 (Contract):** Once all microservices are upgraded and verified, retire the old column in a subsequent release.
*This guarantees that rolling back a service container to a previous image version never encounters missing database columns or constraint violations.*

### Archive-Before-Drop Standard (Zero-Data-Loss Schema Deletion)
In production, Flyway backout/undo scripts cannot bring back destroyed data (re-adding a dropped column only fills it with `NULL`s).
Therefore, **raw `DROP TABLE` or `DROP COLUMN` statements are strictly prohibited** in Flyway migrations:
- **Retiring a column:** Rename the column using the `_archive_` prefix:
  ```sql
  ALTER TABLE accounts RENAME COLUMN legacy_phone TO _archive_202610_legacy_phone;
  ```
  *If a rollback is required, an automated migration simply renames it back with 0 data loss.*
- **Retiring a table:** Rename the table with the archive timestamp:
  ```sql
  ALTER TABLE old_orders RENAME TO _archive_old_orders_202610;
  ```
- **Lifecycle & Retention:** Archived tables and columns must remain physically on disk for at least **90 days** before a scheduled cleanup migration drops them permanently.

### Automated Pre-Migration Deployment Snapshots
Before any deployment that contains pending Flyway migrations is booted, an automated snapshot must be taken:
```bash
/opt/alldare/alldare-infrastructure/scripts/backup-db.sh cluster
```
If container health checks fail post-deployment, the database can be immediately recovered to the pre-deployment state.

### Selective Table Restore Procedure (`restore-table.sh`)
If a catastrophic migration destroys or corrupts a specific table, performing a full database restore wipes out all concurrent live user activity (posts, payments, comments) across other tables.
Instead, execute a **Selective Table Restore**:
```bash
cd /opt/alldare/alldare-infrastructure/scripts
./restore-table.sh ../backups/backup_cluster_20261018_120000.sql <table_name> <target_database>
```
*The script provisions an isolated temporary recovery database, extracts only the specified table via `pg_dump`, streams it into the target database, validates row counts, and drops the temporary database.*

---

## 5. Post-Incident Review & Root Cause Analysis (RCA)

Following any Sev-1 or Sev-2 incident, a blameless postmortem must be published within **48 hours**:
1. **Incident Timeline:** Sequence of events from first anomaly to recovery.
2. **Root Cause:** Technical trigger and underlying architectural vulnerability.
3. **Mitigation Effectiveness:** Did the rollback Tier achieve its target RTO?
4. **Preventive Action Items:** Specific GitHub issues created to prevent recurrence (e.g., adding automated regression tests, tuning Alertmanager thresholds).
