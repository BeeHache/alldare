# Agent Context: `scripts/` (Operational Toolchain)

> [!IMPORTANT]
> This directory houses the mission-critical operational toolchain, cloud lifecycle automations, testing frameworks, and multi-repository management utilities for the Harborline Platform. Do not execute major structural reorganizations, script deprecations, or cloud automation changes without proposing a step-by-step plan and receiving explicit user alignment first.

---

## 1. Directory Purpose & Architecture

The `scripts/` directory serves as the centralized automation engine for the entire platform. It decouples operational tasks into six specialized subdirectories:
* **`cloud/`**: DigitalOcean Droplet lifecycle (`production.sh`, `staging.sh`, `staging-reaper.sh`), Cloudflare edge & DNS automation (`cloudflare.sh`, `sync-cloudflare-ufw.sh`), and Spaces S3 provisioning (`manage-spaces.py`).
* **`local/`**: Local simulated cloud infrastructure (`start/stop-local-infrastructure.sh`), Droplet B staff admin enclave (`start/stop-droplet-b.sh`), and local Phase 0 stacks.
* **`testing/`**: Automated verification test suites (`smoke-test-phase0.sh`, `run-staging-tests.sh`, `security-scan-phase0.sh`, `verify-route-parity.sh`, and 15 targeted security tests).
* **`mobile/`**: Android emulator management, KMP APK compilation, deployment, and logcat tailing.
* **`workspace/`**: Multi-repository operations across all 29 platform repositories (`repos.sh`, `checkout-and-pull-master.sh`, `run-in-each.sh`, `install-git-hooks.sh`, `set-platform-version.sh`, `push-all-repos.sh`, `commit-all-*.sh`).
* **`utils/`**: Test media generation and internal event injection.

---

## 2. Core Agent Constraints & Scripting Standards

### 1. Robust Workspace Root Determination
Never assume a fixed relative depth or hardcode path structures. When determining the platform root directory (`ROOT_DIR` or `WORKSPACE_ROOT`), always use the dynamic fallback pattern:

```bash
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
if [[ -f "${SCRIPT_DIR}/../../setup-workspace.sh" ]]; then
  ROOT_DIR="$(cd -- "${SCRIPT_DIR}/../.." && pwd -P)"
elif [[ -f "${SCRIPT_DIR}/../setup-workspace.sh" ]]; then
  ROOT_DIR="$(cd -- "${SCRIPT_DIR}/.." && pwd -P)"
else
  ROOT_DIR="$(git rev-parse --show-toplevel 2>/dev/null || (cd -- "${SCRIPT_DIR}/../.." && pwd -P))"
fi
```
This guarantees the script correctly identifies the repository root whether executed directly from its category folder (`scripts/cloud/`), via a symlink in `scripts/`, or dispatched via `./harborline`.

### 2. Defensive Bash Programming Standards
* **Error Trapping**: Every shell script must start with defensive error handling:
  ```bash
  #!/usr/bin/env bash
  set -Eeuo pipefail
  ```
* **Clean Exit & Cleanup**: Scripts creating temporary files or background tasks must register an `EXIT` / `INT` / `TERM` trap for deterministic cleanup.
* **Quoting & Paths**: Always double-quote variables containing file paths or command substitutions (e.g. `"${ROOT_DIR}/scripts/..."`).
* **Portability**: Write POSIX/Bash-compatible logic. Avoid non-standard extensions or undocumented shell builtins.

### 3. Dry-Run & Non-Interactive Approval Support
Any script performing infrastructure provisioning, droplet mutations, DNS changes, or database modifications **must** support:
* `--dry-run`: Logs planned actions and API payloads without modifying cloud state.
* `-y` / `--yes`: Auto-approves destructive operations in CI/CD environments.

### 4. Backwards-Compatibility Symlinks & CLI Registration
* **Symlink Maintenance**: If you add, move, or rename a script in a category subfolder (`scripts/<category>/<script>.sh`), create or update the matching relative symlink in `scripts/` (`cd scripts && ln -s <category>/<script>.sh <script>.sh`). Many CI pipelines (`deploy-production.yml`, `deploy-staging.yml`) rsync `scripts/` to remote droplets and expect canonical flat paths.
* **Unified CLI Integration**: When introducing a new operational script, register it in the root `./harborline` CLI dispatcher under the appropriate domain subcommand.

### 5. Secrets & Credentials Isolation
* **Zero Secret Leakage**: Live OAuth secrets, private RSA keys, or cloud API tokens must **never** be hardcoded in scripts or committed to version control.
* **Environment Sourcing**: Scripts requiring cloud credentials should safely load from `${ROOT_DIR}/.env.cloud` or `${ROOT_DIR}/.env` using `set -a && source ... && set +a`.

---

## 3. Multi-Repo & Git Rules for Agents

* **Trunk-Based Development**: All platform repositories develop on `master`. Long-lived feature branches are forbidden.
* **No Direct Commits or Merges to Master**:
  * Direct commits and direct pushes to `master` are strictly prohibited (enforced by the `.githooks/pre-push` hook installed via `scripts/workspace/install-git-hooks.sh` and GitHub Rulesets).
  * Always create short-lived feature branches (`feat/...`, `fix/...`, `chore/...`).
  * Submit Pull Requests using the GitHub CLI (`gh pr create`).
  * Never run `gh pr merge`, `git merge master`, or `git rebase` into `master`; merging is reserved for maintainers and CI pipelines.

---

## 4. Verification & Testing Checklist for Agents

Before committing changes to any file in `scripts/` or `harborline`:
1. **Bash Syntax Check**:
   ```bash
   find scripts/ -type f -name "*.sh" -exec bash -n {} +
   bash -n harborline
   ```
2. **Python Syntax Check**:
   ```bash
   find scripts/ -type f -name "*.py" -exec python3 -m py_compile {} +
   ```
3. **CLI Help & Dry-Run Verification**:
   ```bash
   ./harborline --help
   ./harborline local --help
   ./harborline test --help
   ./harborline mobile --help
   ./harborline repo --help
   ./harborline test list
   ./harborline repo list
   ```
4. **Targeted Script Validation**:
   ```bash
   ./scripts/cloud/production.sh --help
   ./scripts/cloud/staging.sh --help
   ./scripts/cloud/cloudflare.sh --help
   ./scripts/testing/verify-route-parity.sh
   ```
