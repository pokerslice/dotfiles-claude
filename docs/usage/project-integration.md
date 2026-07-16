# Project Integration: Layer Verification onto Existing Pipelines

How to integrate Java, .NET, or React projects with the board verification loop, without changing your existing build/deploy pipeline.

## The integration pattern: layer verification onto existing ACA requirement-test pipelines

Azure Container Apps (ACA) projects already have build/test/deploy pipelines. To plug into the Requirements-to-Release verification loop, you **layer on** a verification write-back step rather than replacing anything:

1. **Add a `board.env`** to the project root (org, project, component).
2. **(Optional) Configure a custom process profile** if your Azure DevOps process uses different work item type names, custom field names, or state names than the shipped default.
3. **Write requirement tests** carrying `# @verifies REQ-<id>` annotations (or the stack's comment equivalent).
4. **Add a `record-verification` step** to your release pipeline that maps passing `@verifies` tests → Requirement Deliveries on the board.

The existing ACA build/deploy stays unchanged. The board write-back is an additive, post-release step.

## Authentication: short-lived AAD by default (do not reach for a PAT)

**You almost never need a PAT.** The board scripts authenticate with a
**short-lived AAD token** acquired from your `az login` session, and only fall
back to a static PAT when no `az` session exists. This is the zero-trust
direction the tooling already took (REQ-377); the board-audit path refuses a PAT
outright.

| Context | Use | Setup |
|---|---|---|
| **Local / agent work** | Short-lived AAD token | `az login` — that's it. No credential in any file. |
| **CI/CD (preferred)** | Workload-identity service connection (OIDC) | Pipeline gets short-lived AAD tokens; no stored secret. |
| **CI/CD (legacy fallback)** | PAT as a secret variable | Only if OIDC unavailable. Never in a committed file. |

How it resolves (`scripts/boards/azuredevops.sh:_resolve_auth`):

1. Try AAD: `az account get-access-token --resource 499b84ac-1321-427f-aa17-267ca6975798`
   (the resource GUID is the same for every Azure DevOps org — nothing to configure).
2. Else use `AZURE_DEVOPS_EXT_PAT` if set (PAT basic auth).
3. Else DRY-RUN (logs intended writes, exits 0).

**If a tool or agent asks you for a PAT during local work, the fix is `az login`,
not minting a PAT.** A stale `AZDO_PAT=` line in a project `.env` is a common
trap: nothing reads it, but its presence trains both you and the agent to reach
for a PAT. Delete it.

## Code hosted on Azure DevOps (not just the board)

The board write-back above works the same whether your **code** lives in GitHub
or Azure DevOps. But when the **repo itself** is on Azure DevOps
(`dev.azure.com/<org>/<project>/_git/<repo>`), two more things change — and they
do **not** need a PAT either:

- **PRs:** use `az repos pr create`, not `gh pr create`. This overrides the
  global "prefer `gh` CLI" default for that repo — note it in the project
  `CLAUDE.md` so agents don't reach for `gh`.
- **git push / clone:** Git Credential Manager handles `dev.azure.com` via
  AAD/OAuth (check: `git config --get credential.<https://dev.azure.com>.helper`).
  No PAT, no `gh`. Keep `az login` current and GCM does the rest.

## 1. Add a board.env

Copy the template to the project root:

```sh
cp ~/.claude/templates/board.env.example ./board.env
```

Edit `board.env` and fill in your board coordinates:

```sh
# board.env
BOARD_PLATFORM=azuredevops
AZDO_ORG=your-org
AZDO_PROJECT=YourProject
AZDO_COMPONENT=your-aca-service-name
AZDO_COMPONENT_ID=456
```

- `AZDO_COMPONENT` — the component name (the work item representing this ACA service on the board).
- `AZDO_COMPONENT_ID` — the work item ID of the component.

**Commit `board.env` to the repo.** It is not a secret; it only contains project identifiers. The PAT stays in environment variables or CI secrets.

## 2. (Optional) Configure a custom process profile

The board scripts use a **process profile** to define work item type names, custom
field names, state names, and tags for your Azure DevOps process template. The
**default profile** (`scripts/boards/default-process.json`) targets the "Agile with
Agent Support" custom process used by this project.

If your project uses a **different Azure DevOps process** (e.g., standard Agile,
Scrum, CMMI, or a custom template with different WIT/field/state names), create a
**`board-process.json`** file at your repository root to override the default:

```sh
# Copy the default profile as a starting template
cp scripts/boards/default-process.json board-process.json
```

Edit `board-process.json` to match your process:

```json
{
  "workItemTypes": {
    "story": "User Story",
    "requirement": "Requirement",
    "requirementDelivery": "Requirement Delivery",
    "epic": "Epic",
    "feature": "Feature",
    "component": "Component"
  },
  "fields": {
    "targetComponentId": "Custom.TargetComponent",
    "verificationResult": "Custom.Result",
    "verificationMethod": "Custom.Method",
    "verificationDate": "Custom.Date",
    "verificationVersion": "Custom.Version",
    "pipelineUrl": "Custom.PipelineUrl",
    "pipelineId": "Custom.PipelineId",
    "componentId": "Custom.ComponentID",
    "validFrom": "Custom.ValidFrom"
  },
  "states": {
    "storyReady": "New",
    "storyInProgress": "Active",
    "storyDeployed": "Resolved",
    "storyReleased": "Closed",
    "requirementDraft": "Draft",
    "requirementReview": "Review",
    "requirementApproved": "Approved",
    "rdUnreleased": "New",
    "rdReleased": "Closed",
    "rdFailing": "Failed"
  },
  "readyTag": "ready"
}
```

**Alternatively**, set `BOARD_PROFILE=/path/to/your-profile.json` to use a profile
from a different location.

**Resolution order:**
1. `$BOARD_PROFILE` (explicit path, if set)
2. `board-process.json` at repository root (project-specific override)
3. `scripts/boards/default-process.json` (shipped default for this project)

**When to create a custom profile:**
- Your Azure DevOps project uses a different process template (standard Agile, Scrum, etc.)
- Your custom process uses different work item type names or custom field names
- Your state workflow differs from the default (e.g., different state names or transitions)
- You want to use a different ready tag (default: `agent-ready`)

**When to keep the default:**
- Your project uses the "Agile with Agent Support" custom process (this project's process)
- You are setting up a NEW project and can import the same process template

See `scripts/boards/default-process.json` for the full schema and required keys.

## 3. Write requirement tests with @verifies annotations

Requirement tests prove that a Requirement's BDD behavior is satisfied. They carry a special comment annotation that maps the test to the Requirement:

```
# @verifies REQ-<id>
```

The test name should also include the Requirement id for readability:

```
@test "REQ-<id>: <scenario assertion>" { ... }
```

The test runner and file layout are implementation details of the Story and may change without touching the Requirement. The `@verifies` annotation is the durable link.

### Java (JUnit)

```java
// @verifies REQ-123
@Test
@DisplayName("REQ-123: User can log in with valid credentials")
public void testUserLoginWithValidCredentials() {
    // Given a registered user
    User user = userRepository.findByEmail("test@example.com");

    // When they log in with valid credentials
    LoginResponse response = authService.login("test@example.com", "password123");

    // Then they receive an auth token
    assertNotNull(response.getToken());
    assertTrue(response.isSuccess());
}
```

Harvest test results from JUnit's XML output (Surefire/Failsafe reports). The parser reads `<testcase classname="..." name="...">` and maps passing tests back to `@verifies` annotations in the source.

### .NET (xUnit)

```csharp
// @verifies REQ-124
[Fact(DisplayName = "REQ-124: User cannot log in with invalid credentials")]
public void UserCannotLoginWithInvalidCredentials()
{
    // Given a registered user
    var user = _userRepository.FindByEmail("test@example.com");

    // When they attempt login with wrong password
    var result = _authService.Login("test@example.com", "wrong-password");

    // Then login fails
    Assert.False(result.IsSuccess);
    Assert.Null(result.Token);
}
```

Harvest from xUnit's XML or TRX output. The `@verifies` annotation in the source maps to the test's `DisplayName` or method name.

### React / JavaScript (Jest)

```javascript
// @verifies REQ-125
test('REQ-125: Dashboard shows user greeting after login', async () => {
  // Given a logged-in user
  const user = { name: 'Alice', email: 'alice@example.com' };
  await login(user);

  // When the dashboard loads
  render(<Dashboard />);

  // Then the user sees their name in the greeting
  expect(screen.getByText(/Welcome, Alice/i)).toBeInTheDocument();
});
```

Harvest from Jest's JSON output. The `@verifies` annotation in the test file maps to the test's `name` or `title`.

## 4. Add a record-verification step to your release pipeline

After the release is tagged and deployed, run `scripts/record-verification.sh` to harvest `@verifies` annotations and write verification evidence to the board.

### Azure Pipelines (azure-pipelines.yml)

```yaml
# After your deploy stage
- stage: RecordVerification
  dependsOn: Deploy
  jobs:
    - job: RecordVerification
      steps:
        - checkout: self

        - bash: |
            version="$(Build.BuildNumber)"  # or git describe --tags --abbrev=0
            pipeline_url="$(System.CollectionUri)$(System.TeamProject)/_build/results?buildId=$(Build.BuildId)"
            pipeline_id="$(Build.BuildId)"

            bash scripts/record-verification.sh \
              --version "$version" \
              --platform azuredevops \
              --method "Automated Test" \
              --pipeline-url "$pipeline_url" \
              --pipeline-id "$pipeline_id"
          displayName: Record verification on requirement deliveries
          env:
            AZURE_DEVOPS_EXT_PAT: $(AZURE_DEVOPS_PAT)  # secret variable
            BOARD_PLATFORM: azuredevops
```

Set `AZURE_DEVOPS_PAT` as a secret variable in your pipeline library. Until the secret is configured, the write-back runs in safe dry-run mode (logs intended updates, exits 0, does not fail the release).

### GitHub Actions (.github/workflows/release.yml)

```yaml
- name: Record verification on requirement deliveries
  env:
    AZURE_DEVOPS_EXT_PAT: ${{ secrets.AZURE_DEVOPS_PAT }}
    BOARD_PLATFORM: azuredevops
  run: |
    version="${{ github.ref_name }}"  # tag name
    pipeline_url="${{ github.server_url }}/${{ github.repository }}/actions/runs/${{ github.run_id }}"
    pipeline_id="${{ github.run_id }}"

    bash scripts/record-verification.sh \
      --version "$version" \
      --platform azuredevops \
      --method "Automated Test" \
      --pipeline-url "$pipeline_url" \
      --pipeline-id "$pipeline_id"
```

Set `AZURE_DEVOPS_PAT` as a repository secret.

## How the verification write-back works

1. **Harvest test results.** The script runs the requirement test suite (or reads a TAP/XML/JSON file you pass via `--test-results`).

2. **Map `@verifies` annotations to results.** For each test, the script extracts the REQ id from the test name and maps it to Pass/Fail based on the test's status.

3. **Update each Requirement's Delivery.** For each Requirement verified by at least one test, the script:
   - Finds or creates the Requirement Delivery (RD) work item for that Requirement + component.
   - Updates the RD with:
     - `Custom.VerificationResult` (Pass or Fail)
     - `Custom.VerificationMethod` (Automated Test)
     - `Custom.VerificationVersion` (the release version tag)
     - `Custom.VerificationDate` (release date)
     - `Custom.PipelineUrl` and `Custom.PipelineId` (pipeline evidence)
   - Transitions the RD state (`Released` for Pass, `Failing` for Fail).
   - Ensures the RD → Component `Related` link exists.

The write-back is **board-platform-agnostic**. The `BOARD_PLATFORM` variable (from `board.env`) selects the adapter (`azuredevops` today; JIRA/GitHub adapters can be added later).

## Board-agnostic port

The board port (`scripts/boards/port.sh`) is platform-neutral. It delegates to the active adapter (`scripts/boards/azuredevops.sh`, etc.) so JIRA or GitHub can be swapped in later without touching the project integration.

The `board.env` file selects the platform:

```sh
BOARD_PLATFORM=azuredevops
```

When a JIRA adapter is added, change `BOARD_PLATFORM=jira` and the rest stays the same.

## Example: Java ACA service

Project: `account-service` (Java, Spring Boot, deployed to Azure Container Apps).

1. **Add `board.env`**:
   ```sh
   # board.env (at project root)
   BOARD_PLATFORM=azuredevops
   AZDO_ORG=kjell0687
   AZDO_PROJECT=KjellDev
   AZDO_COMPONENT=account-service
   AZDO_COMPONENT_ID=500
   ```

2. **Write requirement tests**:
   ```java
   // src/test/java/com/example/account/RequirementTests.java
   // @verifies REQ-200
   @Test
   @DisplayName("REQ-200: User can create an account with valid email")
   public void testUserCanCreateAccountWithValidEmail() {
       // Given no existing account for the email
       assertNull(accountRepository.findByEmail("new@example.com"));

       // When the user creates an account
       Account account = accountService.create("new@example.com", "password123");

       // Then the account exists
       assertNotNull(account.getId());
       assertEquals("new@example.com", account.getEmail());
   }
   ```

3. **Add the verification step to `azure-pipelines.yml`**:
   ```yaml
   - stage: RecordVerification
     dependsOn: Deploy
     jobs:
       - job: RecordVerification
         steps:
           - checkout: self

           - bash: |
               version="$(Build.BuildNumber)"
               pipeline_url="$(System.CollectionUri)$(System.TeamProject)/_build/results?buildId=$(Build.BuildId)"
               pipeline_id="$(Build.BuildId)"

               bash scripts/record-verification.sh \
                 --version "$version" \
                 --platform azuredevops \
                 --method "Automated Test" \
                 --pipeline-url "$pipeline_url" \
                 --pipeline-id "$pipeline_id"
             displayName: Record verification
             env:
               AZURE_DEVOPS_EXT_PAT: $(AZURE_DEVOPS_PAT)
               BOARD_PLATFORM: azuredevops
   ```

4. **Deploy and release.** On release, the pipeline:
   - Runs the tests (including `RequirementTests.java`).
   - Harvests `@verifies REQ-200` from the passing test.
   - Updates REQ-200's Requirement Delivery with verification evidence.
   - Stamps Pass, the release version, today's date, and the pipeline URL.

The existing build/deploy stages stay unchanged. The verification write-back is an additive step.

## Related

- [Install and setup](install.md) — clone and configure the repo
- [Board flow](board-flow.md) — the full plan → refinement → orchestrator → release loop
- [Work-item schema](../work-item-schema.md) — authoritative WIT/field/state definitions
