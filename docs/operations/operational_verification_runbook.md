# Operational Verification & Local Execution Runbook

This runbook defines the operational verification commands, testing workflows, and local execution procedures for validating the Alldare Platform across both development environments and production rollouts.

For production cloud provisioning instructions, refer to [`production_cloud_provisioning_runbook.md`](file:///home/ben/Projects/alldare/docs/operations/production_cloud_provisioning_runbook.md). For staging operations, refer to [`ephemeral_staging_runbook.md`](file:///home/ben/Projects/alldare/docs/operations/ephemeral_staging_runbook.md).

---

## 1. Local Environment Verification

### Local Stack Initialization
Initialize submodules, shared libraries, and local container networks:
```bash
./setup-workspace.sh
```

### Start Container Mesh
Launch the Phase 0 local container stack:
```bash
docker compose -f alldare-infrastructure/docker/docker-compose.phase0.local.yml up -d
```

### Automated End-to-End Smoke Test
Run the automated validation suite against the active stack:
```bash
./scripts/smoke-test-phase0.sh
```

### Verify Container Health & Logs
Inspect running container statuses and edge proxy ingress logs:
```bash
# Check service health status
docker compose -f alldare-infrastructure/docker/docker-compose.phase0.local.yml ps

# Inspect gateway ingress logs
docker logs alldare-gateway --tail 50
```

---

## 2. Production Deployment Execution Checklist

When executing a production deployment, follow this sequence using the automated CLI helper [`scripts/production.sh`](file:///home/ben/Projects/alldare/scripts/production.sh) in conjunction with [`production_cloud_provisioning_runbook.md`](file:///home/ben/Projects/alldare/docs/operations/production_cloud_provisioning_runbook.md):

1. **Automated Cloud Provisioning:**
   - Execute multi-phase cloud provisioning:
     ```bash
     ./scripts/production.sh provision --stack phase0
     ```
2. **Deploy Application Containers:**
   - Deploy Phase 0 with automated pre-flight database backup and rolling restart:
     ```bash
     ./scripts/production.sh deploy --stack phase0
     ```
3. **Perimeter Firewall Synchronization:**
   - Enforce Cloudflare-only edge shielding on Droplet A:
     ```bash
     sudo ./scripts/sync-cloudflare-ufw.sh
     ```
4. **Deep Verification & Smoke Testing:**
   - Execute live edge SSL verification, UFW bypass drop checks, and the automated 15-check smoke suite:
     ```bash
     ./scripts/production.sh verify
     ```

---

## Related Documentation
- Master Infrastructure Plan: [`master_infrastructure_plan.md`](file:///home/ben/Projects/alldare/docs/infrastructure/master_infrastructure_plan.md)
- Production Provisioning Runbook: [`production_cloud_provisioning_runbook.md`](file:///home/ben/Projects/alldare/docs/operations/production_cloud_provisioning_runbook.md)
- Rollback & Disaster Recovery Runbook: [`rollback_and_disaster_recovery_runbook.md`](file:///home/ben/Projects/alldare/docs/operations/rollback_and_disaster_recovery_runbook.md)
