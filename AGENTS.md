# Workspace Guidelines for AI Agents (AGENTS.md)

This workspace co-locates multiple repositories that collectively make up the Alldare Platform. Follow these rules, architecture patterns, and constraints when making changes.

> [!IMPORTANT]
> Do not make any major backend API modifications, schema changes, or UI updates without proposing and aligning on a plan first.

---

## 🛠️ Architecture & Tech Stack

### 1. Parent Workspace Structure
*   The parent directory is an initialized Git repository tracking coordination scripts and documentation.
*   All microservices and clients reside in untracked nested repositories (ignored via [.gitignore](file:///home/ben/Projects/alldare/.gitignore)).
*   Use [setup-workspace.sh](file:///home/ben/Projects/alldare/setup-workspace.sh) to bootstrap a new environment.

### 2. Core Java Backend Services
*   **Java Version**: JDK 21 (Maven toolchain).
*   **Framework**: Spring Boot 4.x (using Spring 7.x patterns, e.g., `@MockitoBean` for mock injection).
*   **Database**: PostgreSQL. All database entities use `java.util.UUID` for primary/foreign keys and `java.time.Instant` (mapped to `TIMESTAMP WITH TIME ZONE`) for timestamps.
*   **Messaging**: Event distribution is handled asynchronously via Redis Streams.
    *   Stream keys and event structures must align with [alldare-common](file:///home/ben/Projects/alldare/alldare-common).
*   **Testing Rules**:
    *   Repository tests should use Testcontainers.
    *   Controller tests should use `@WebMvcTest` with `@MockitoBean`.
    *   Test coverage is aggregated via Jacoco.

### 3. Mobile App (Kotlin Multiplatform)
*   **Location**: [alldare-mobile](file:///home/ben/Projects/alldare/alldare-mobile)
*   **Architecture**: "Shared Logic Only". Business, API client layer, and ViewModels are shared in the `:shared` module. UI views are native Jetpack Compose (Material 3).
*   **API Client**: Automatically generated from [api-contract.yaml](file:///home/ben/Projects/alldare/alldare-mobile/api-contract.yaml) via the OpenAPI generator.
*   **Testing**: Unit tests are located in [commonTest](file:///home/ben/Projects/alldare/alldare-mobile/shared/src/commonTest) using Ktor's `MockEngine`.
*   **Run command**: Run Gradle tasks using JDK 21.

---

## 🚀 Running & Debugging the Emulator (Native Host)
*   **Start the Emulator**: Run the helper script in the root directory to find and launch your native Android Virtual Device (AVD):
    ```bash
    ./start-emulator.sh [optional_avd_name]
    ```
*   **APK Deployment**: Run the helper script in the root directory to compile the Kotlin Multiplatform project and deploy/launch the APK on the emulator:
    ```bash
    ./deploy-to-emulator.sh
    ```

---

## 📜 Coding & Style Standards
*   **UI Guidelines**: Raw database IDs (such as UUID strings) must never be displayed to the end-user. Always resolve them to user-friendly attributes (such as usernames or display names) in user-facing views.
*   **Docstrings & Comments**: Always preserve existing comments and documentation unless explicitly requested to modify them.
*   **JSON Serialization**: Ignore unknown keys when deserializing REST responses (`ignoreUnknownKeys = true` in Kotlin / Jackson).
*   **Error Handling**: Event listeners must catch serialization and processing exceptions gracefully to avoid blocking the message streams.
*   **Git Commits**: Do not commit code unless you are expressly told to. Committing of code should not be a part of any implementation plan.
*   **Iconography**: Iconography must be consistent across all user interfaces. Visual representations (likes, comments, reposts, share, and navigation icons) must map to the same design symbols in both the Kotlin mobile app and the Angular web UI.
