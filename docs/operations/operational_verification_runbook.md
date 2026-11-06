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

When executing a production deployment, follow this high-level sequence in conjunction with [`production_cloud_provisioning_runbook.md`](file:///home/ben/Projects/alldare/docs/operations/production_cloud_provisioning_runbook.md):

1. **Initialize Private VPC:**
   - Provision `10.106.0.0/16` in DigitalOcean `nyc3` via `doctl vpcs create --name alldare-vpc-nyc3 --region nyc3 --ip-range 10.106.0.0/16`.
2. **Deploy Droplets:**
   - Launch Droplet A (Public Core Node) and Droplet B (Isolated Admin Node) within the private VPC.
3. **Apply Cloud Firewall Rules:**
   - Droplet A: Allow inbound `80`, `443` from Cloudflare IP ranges only; allow private VPC traffic from Droplet B.
   - Droplet B: Drop all inbound `0.0.0.0/0`; allow outbound HTTPS/UDP only for `tailscaled` mesh connectivity.
4. **Deploy Database & Storage:**
   - Attach DO Managed PostgreSQL 16 cluster and provision DO Spaces bucket (`alldare-media-prod`) with Spaces CDN enabled.
5. **Run Production Smoke Verification:**
   - Run `./scripts/smoke-test-phase0.sh` against the production domain to certify health across all microservices.

---

## Related Documentation
- Master Infrastructure Plan: [`master_infrastructure_plan.md`](file:///home/ben/Projects/alldare/docs/infrastructure/master_infrastructure_plan.md)
- Production Provisioning Runbook: [`production_cloud_provisioning_runbook.md`](file:///home/ben/Projects/alldare/docs/operations/production_cloud_provisioning_runbook.md)
- Rollback & Disaster Recovery Runbook: [`rollback_and_disaster_recovery_runbook.md`](file:///home/ben/Projects/alldare/docs/operations/rollback_and_disaster_recovery_runbook.md)
