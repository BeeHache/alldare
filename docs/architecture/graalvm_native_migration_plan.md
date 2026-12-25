# GraalVM Native Image Migration Plan

**Status:** Proposed  
**Date:** 2026-12-11  
**Target Stack:** Java 25, Spring Boot `4.1.0-RC1`, Oracle GraalVM 25 (GFTC)

---

## 1. Executive Summary & Architectural Decisions

This plan defines the phased migration of Harborline's Java microservices from standard JVM (`eclipse-temurin:25-jre`) containers to **Oracle GraalVM 25 Native Image (AOT)** binaries, with a pragmatic hybrid fallback to GraalVM 25 JIT where third-party native-incompatible libraries block AOT compilation.

| Decision Area | Agreed Choice | Rationale |
| :--- | :--- | :--- |
| **Execution Model** | Hybrid phased rollout targeting Native Image across stateless services first, then stateful services | Reduces memory footprint (RSS) and startup time on Droplet A while isolating high-risk stateful dependencies (`chronicle-queue`, Hibernate, `valkey-glide` JNI) |
| **GraalVM Distribution** | **Oracle GraalVM 25** (GFTC, $0 for production/commercial use) | Provides G1GC and Profile-Guided Optimization (PGO) on Linux x86_64/aarch64 for latency-sensitive BFFs |
| **Incompatible Library Strategy** | GraalVM Tracing Agent + Spring AOT `RuntimeHints` first; replace/abstract or keep service on GraalVM 25 JIT if blocked | Avoids risky rewrites upfront while keeping a clear path to 100% native or targeted JIT fallback |
| **Build & Local Dev** | Opt-in Maven `native` profile + parameterized Dockerfiles (`BUILD_MODE=jvm\|native`) | Keeps local developer inner-loop fast on JVM while CI/production builds Native Images |
| **Runtime Base Image** | `debian:bookworm-slim` (or `ubuntu:24.04`) | Full `glibc` compatibility for `valkey-glide` Rust FFI (`libglide_rs.so`) and Netty, preserving `curl`/`wget` healthchecks and non-root `harborline:harborline` (`10001:10001`) |
| **GC & PGO** | Serial GC by default for minimal RSS (G1GC opt-in for BFFs/high-throughput services); defer PGO to Phase 2+ | Minimizes baseline RAM on single-droplet deployments and avoids two-pass instrumented CI builds initially |
| **CI Build Execution** | GitHub Actions **matrix** in `.github/workflows/publish-containers.yml` (`ubuntu-latest`, `-J-Xmx10g` per service) | Prevents OOM and keeps total CI wall-clock time ~4–6 min instead of 45–60+ min sequential |
| **Verification Gate** | Keep unit tests, Testcontainers, and $\ge 80\%$ JaCoCo check on JVM (`mvn verify`); add **Native Container Smoke Test** in CI | JaCoCo does not instrument native binaries; smoke tests verify AOT reflection, JNI, and serialization at runtime |

---

## 2. Service Inventory & Risk Profile

### Stateless Services (`harborline-parent`)
- **`harborline-api`** (BFF / API Gateway): Uses `spring-boot-starter-web`, `net.devh:grpc-client-spring-boot-starter` (`3.1.0.RELEASE`), `springdoc-openapi-starter-webmvc-ui` (`2.8.5`), `resilience4j`, `harborline-common`. **Primary risk:** `net.devh` gRPC reflection/BeanPostProcessors and Springdoc AOT hints.
- **`harborline-admin-api`** (Staff BFF): Similar profile to `harborline-api` plus `spring-boot-starter-oauth2-resource-server`.
- **`harborline-ads`** (Ad Network & Auction Gateway): `spring-boot-starter-web`, `spring-boot-starter-data-redis`, `net.devh:grpc-server-spring-boot-starter`.
- **`harborline-notifications`** (Stateless SSE/Push Router): Includes `io.valkey:valkey-glide` (`2.5.3`) and `harborline-common-stateful` (excluding JPA and `chronicle-queue`). **Primary risk:** `valkey-glide` bundles a Rust JNI shared library (`libglide_rs.so`), requiring JNI and reflection metadata.

### Stateful Services (`harborline-parent-stateful`)
- **Services:** `harborline-auth`, `harborline-admin`, `harborline-posts`, `harborline-feeds`, `harborline-comments`, `harborline-profiles`, `harborline-media`, `harborline-podcasts`, `harborline-statistics`, `harborline-financial`.
- **Shared Stateful Outbox (`harborline-common-stateful`):** `OutboxAutoConfiguration`, `ChronicleOutboxPublisher`, `ChronicleOutboxFlusher`, `ChronicleRetentionReaper`, and `TransactionalOutboxCoordinator` wrap `net.openhft:chronicle-queue` (`2026.6`).
- **Primary Risks:**
  1. `chronicle-queue` uses `sun.misc.Unsafe`, off-heap `mmap`, `MethodHandles`, and runtime wire serialization. If Tracing Agent + `RuntimeHints` cannot resolve all dynamic class-loading paths, `OutboxAutoConfiguration` provides a single abstraction point to swap in a native-compatible L1 WAL or keep affected stateful services on GraalVM 25 JIT.
  2. Hibernate / Spring Data JPA + Flyway + PostgreSQL (`42.7.11`) + Jackson 2/3 bridge (`jackson3.version` `3.1.2`, `jackson2.version` `2.18.2` for Hibernate 7.2 `FormatMapper`).

---

## 3. Phased Rollout Plan

All repository changes follow Harborline's Trunk-Based Development workflow: short-lived feature branches submitted via PRs to `master`.

### Phase 1 — Build Foundation & CI Templates
1. **`harborline-parent/pom.xml`:**
   - Add an opt-in `<profile><id>native</id>` configuring `org.graalvm.buildtools:native-maven-plugin` and `spring-boot-maven-plugin` (`process-aot` execution).
   - Add `<native.buildArgs>` property (defaulting to `--no-fallback`, `-J-Xmx10g`, and configurable GC `--gc=serial` / `--gc=G1`).
   - Ensure default `mvn verify` / `mvn package` remains unchanged (JVM + $\ge 80\%$ JaCoCo).
2. **`harborline-common`:**
   - Verify all shared DTOs, Protobuf classes, and Jackson/gRPC contracts expose any required `RuntimeHints` or `reflect-config.json` centrally so downstream services do not duplicate hints.
3. **CI Workflows (`.github/workflows/`):**
   - Update `reusable-service-ci.yml` with an optional native build + **Native Container Smoke Test** step (boot container, wait for `/actuator/health` HTTP 200).
   - Update `publish-containers.yml` to build Java services via a parallel **matrix** passing `--build-arg BUILD_MODE=native`.

### Phase 2 — Canary Stateless BFF (`harborline-api`)
1. Parameterize `harborline-api/Dockerfile` with `ARG BUILD_MODE=jvm`:
   - `jvm` path: existing `maven:3.9-eclipse-temurin-25` -> `eclipse-temurin:25-jre`.
   - `native` path: `container-registry.oracle.com/graalvm/native-image:25` (`mvn -Pnative -DskipTests package`) -> `debian:bookworm-slim` with `curl`, non-root user `harborline:harborline` (`10001`), and binary entrypoint.
2. Run the GraalVM Tracing Agent (`-agentlib:native-image-agent=config-merge-dir=...`) against `harborline-api` integration/smoke tests to capture `net.devh` gRPC, `springdoc`, `resilience4j`, and Jackson 3 reflection/resource hints.
3. Validate `/actuator/health`, OpenAPI endpoint, and downstream gRPC client calls in staging, comparing startup time and RSS against the JVM baseline.

### Phase 3 — Remaining Stateless Services
1. Roll out parameterized `Dockerfile` + `native` profile build to **`harborline-admin-api`** and **`harborline-ads`**.
2. Roll out to **`harborline-notifications`**:
   - Capture `io.valkey:valkey-glide` (`libglide_rs.so`) JNI + callback reflection metadata via the GraalVM Tracing Agent and persist under `META-INF/native-image/` (or a `RuntimeHintsRegistrar` in `harborline-common-stateful` if shared).
   - Verify SSE streaming and Valkey Stream consumption under the native binary.

### Phase 4 — Stateful Services & Chronicle Queue Resolution
1. **`harborline-common-stateful`:**
   - Attempt AOT + Tracing Agent metadata for `ChronicleOutboxPublisher` / `ChronicleOutboxFlusher` and `valkey-glide`.
   - **Decision Gate:** If `chronicle-queue` (`2026.6`) fails AOT compilation or runtime execution due to `sun.misc.Unsafe` / runtime class generation, either:
     - Implement a native-compatible L1 WAL alternative behind `OutboxAutoConfiguration`, **or**
     - Keep stateful services on **Oracle GraalVM 25 (JIT mode)** while stateless services run as Native Images.
2. Roll out across stateful services in waves (starting with `harborline-auth` as the stateful canary, followed by `harborline-posts`, `harborline-feeds`, `harborline-comments`, `harborline-profiles`, `harborline-podcasts`, `harborline-statistics`, `harborline-financial`, `harborline-media`, `harborline-admin`), verifying Flyway migrations, Hibernate AOT, and Testcontainers/smoke tests per service.

---

## 4. Phase 5 (Future Optimization) — PGO & Footprint Tuning
Once Native Image builds are stable in staging/production:
- Enable `--gc=G1` selectively on high-throughput BFFs (`harborline-api`, `harborline-admin-api`) if tail latency benefits outweigh the small RSS increase over Serial GC.
- Introduce two-pass **Profile-Guided Optimization (PGO)** (`--pgo-instrument` -> `k6` load profile -> `--pgo`) in CI for hot-path services.
