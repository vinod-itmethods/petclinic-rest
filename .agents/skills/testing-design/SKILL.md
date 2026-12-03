---
name: testing-design
description: >
  Use when writing, reviewing, or modifying test files in any project.
  Applies when creating new test files, deciding which test tier to use, setting up test suites,
  adding build tags, linking tests to requirements via `swr.Covers`, implementing tests from a
  spec in `docs/superpowers/specs/`, or verifying Fit Criteria from `requirements/swr/`.
  Triggers on any task involving _test.go files, SWR-based test coverage, or spec-to-test mapping.
---

# Go Testing Design Principles

This skill defines the four test tiers used in the repository, their build tags, suite conventions,
and package naming rules. Follow these principles exactly when writing or reviewing test code.

## Focused local validation

Choose checks for the changed behavior before running them. Local development,
review fixes, rebases, and landing do not require a full-suite run.

1. Identify the owning project, changed behavior, and direct callers.
2. Choose the smallest test tier that proves the behavior.
3. Select the package, test file, suite, or test within that tier.
4. Run relevant lint, type, build, or Dagger checks for the changed surface.
5. Broaden only when a failure or shared contract requires more coverage.
6. Record the commands, results, scope, and limitations in the MR.

Use affected-project queries to find candidates, not as a mandatory execution
list. A failed query is an error. An empty result does not authorize a
repository-wide fallback. Inspect the diff and select relevant checks.
Documentation-only changes need link and content checks. Run governance
validation when ADRs or requirements change.

Examples use Nx as the entry point:

```bash
# One Go test in its owning package. Partial runs do not write coverage.
npx nx run <project>:test --packages=./path/to/package --goTestArgs='-run=^TestSuite$/^TestMethod$' --coverage=false
# One TypeScript test file, relative to the project root.
npx nx run reign-executors:test --include=src/executors/dagger/executor.spec.ts
# One e2e suite or test. These targets start their dependencies through Dagger.
npx nx run reign-extauth-e2e:e2e --testFilter='^TestExtauthE2E$'
npx nx run reign-extauth-e2e:e2e --testFilter='^TestExtauthE2E$/^Test01_HealthCheck$'
npx nx run @reign/management-e2e:e2e --testFilter='operator session'
```

Replace example test names with existing names. Go uses `-run` expressions:
select the top-level `Test...` function, then an optional `/TestMethod`.
A method alone needs a parent wildcard: `./^TestMethod$`.
Playwright matches the suite and test title with `--grep`.
A selector that matches no tests fails. Go also rejects selections with only
skipped tests or a missing subtest.
Selected tests must create their own fixtures through setup hooks. Never rely
on another test running first. Collector restart selections retain the WAL
seed and replay phases.

The uncached `e2e` targets support `testFilter` for control-plane, extauth,
collector, stack, factory supervisor, and management. Stack selection covers
its stack tests and collector tests. Focused Go reports export beneath
`dist/focused/<project>/`. They cannot replace canonical CI reports or coverage.
The `verify` targets keep the complete suite and its normal CI cache outputs.
Browser results remain in the Dagger output.

The local `e2e:smoke` targets for control-plane, extauth, and collector also accept `testFilter`.
They require running services. The factory `e2e:k3d` target requires a k3d cluster.
The `forge-cli:e2e` target builds the CLI and selects its binary tests.
These native targets use Go `-run`, reject missing or skipped selections, and write isolated reports without coverage.

```bash
npx nx run reign-extauth-e2e:e2e:smoke --testFilter='^TestSmoke$/^healthz$'
npx nx run reign-factory-supervisor-e2e:e2e:k3d --testFilter='^TestK3dFactoryStackDeploysAndAnswers$'
npx nx run forge-cli:e2e --testFilter='^TestForgeE2ESuite$/^TestHelp_ExitsZero$'
```

The inferred management `e2e:ci*` targets keep their complete CI behavior.
Use `@reign/management-e2e:e2e --testFilter=...` for local browser selection.

Run database boundary suites sequentially when they share Postgres.
Use Dagger-backed targets when the behavior needs real services. Missing
infrastructure and skipped tests are limitations, not passing evidence.
Do not rerun successful checks unless new edits or evidence justify it.

CI retains broader test tiers and coverage gates. Keep coverage thresholds.
A focused run does not establish project coverage. Use `--coverage=false`
for filtered Go unit and integration runs. When fixing a coverage failure,
run the complete required tiers for that project before its coverage gate.

## Test Tiers

### Tier 1: Unit Tests
- **Build tag**: `//go:build unit`
- **Purpose**: Test a single function or type in isolation using mocks for all dependencies
- **Speed**: Milliseconds. Never touch disk, network, or external binaries
- **Package**: Use `package foo_test` (black-box) when testing exported symbols only;
  use `package foo` only when testing unexported symbols
- **Suites**: Always use testify suites
- **Mocks**: Use [mockery](https://vektra.github.io/mockery/)-generated mocks from `mocks/`.
  Run `mockery` to generate; never hand-write mock implementations.
- **Example location**: `tools/forge-cli/gitclient/client_test.go`

### Tier 2: Component Integration Tests
- **Build tag**: `//go:build component`
- **Purpose**: Test the compatibility between two distinct internal components
  (e.g., a service and its gateway), without touching real external programs
- **Speed**: Sub-second. May use in-memory state, temp files, or fake binaries
- **Package**: Use `package foo_test` (black-box)
- **Suites**: Always use testify suites
- **Example**: A merge command test using a gitclient stub that runs against a temp git repo

### Tier 3: Boundary Integration Tests
- **Build tag**: `//go:build boundary`
- **Purpose**: Test the contract between an internal client and its real external dependency
  (e.g., the `git` binary). Verifies real subprocess output can be parsed correctly.
- **Speed**: Seconds. Requires the external tool installed and reachable
- **Skip guard**: Check for dependency status and availability for each test. Ex. call `skipIfNoGit(t)` at test start
- **Package**: Use `package foo_test` (black-box). Boundary tests should not need access to internal functions.
- **Suites**: Always use testify suites for boundary tests — shared `Client` setup belongs
  in `SetupSuite()`, ephemeral resources in `SetupTest()` with `TearDownTest()` cleanup
- **Example location**: `tools/forge-cli/gitclient/client_boundary_test.go`

### Teir 4: Contract Tests
- **Build tag**: `//go:build contract`
- **Purpose**: Test the behaviour of an application based on its declared contracts. ex. API calls, graphql queries, etc.
- **Speed**: Seconds to minutes. Requires critical dependencies to be built _and run_ first.
- **Skip guard**: Check for dependency status and availability for each test. Ex. call `skipIfNoGit(t)` at test start
- **Package**: Use `package foo_test` (black-box). Contract tests should not need access to internal functions.
- **Suites**: Always use testify suites for boundary tests — shared `Client` setup belongs
  in `SetupSuite()`, ephemeral resources in `SetupTest()` with `TearDownTest()` cleanup

### Tier 4: End-to-End Tests
- **Build tag**: none - completely separate nx project from test target.
- **Purpose**: Test the public interface of the CLI binary — run `forge <cmd>` and assert
  stdout/stderr/exit codes. Simulate real workflows using multiple commands.
- **Speed**: Seconds to minutes. Requires dependencies to be built _and run_ first.
- **Suites**: Use testify suites; `SetupSuite()` verifies target binary exists and is executable
- **Example location**: `e2e/forge_e2e_test.go`

## Build Tag Reference

```
// Unit tests     — //go:build unit
// Component      — //go:build component
// Boundary       — //go:build boundary
// Contract       — //go:build contract
// E2E            — separate project
```

Select the relevant tier through [focused local validation](#focused-local-validation).
Do not run each tier by default.

## Testify Suites

Use `suite.Suite` when tests share setup/teardown state. Do not use raw `testing.T` when:
- Multiple tests need the same fixture (temp dir, client instance, seeded data)
- Cleanup must always run regardless of failure
- Tests need setup hooks to run independently

```go
type GitClientBoundarySuite struct {
    suite.Suite
    client *gitclient.Client
}

// Entry point — required
func TestGitClientBoundarySuite(t *testing.T) {
    suite.Run(t, new(GitClientBoundarySuite))
}

func (s *GitClientBoundarySuite) SetupSuite() {
    skipIfNoGit(s.T()) // skip entire suite if dependency missing
    s.client = &gitclient.Client{}
}

func (s *GitClientBoundarySuite) SetupTest() {
    // per-test setup: create ephemeral fixture
}

func (s *GitClientBoundarySuite) TearDownTest() {
    // per-test cleanup
}

func (s *GitClientBoundarySuite) TestCurrentBranch() {
    // use s.client, s.Require(), s.Assert()
}
```

## Package Naming

| Situation | Package name |
|-----------|-------------|
| Testing exported API only | `package foo_test` | <- Always prefer
| Testing unexported symbols | `package foo` | <- Always avoid

The `_test.go` filename suffix is always required regardless of package name.

## Requirement-Based Testing (`swr.Covers`)

Tests in this repo serve two purposes: they prove code correctness AND they document
which software requirements (SWRs) each behaviour satisfies. Use `swr.Covers` from
`libs/testutil/swr` to record that mapping inline in the test body.

### When to call it

Call `swr.Covers` at the top of any test that verifies a Fit Criterion from a
requirement record in `requirements/swr/SWR-XXXX-*.md`. Fit Criterion IDs use
the format `FC-N`, where `N` is the row number from the **Fit Criteria /
Verification** table in the SWR file — e.g., row `1` becomes `"FC-1"`. The
`FC-` prefix is a convention applied at the call site (the table itself shows
plain row numbers).

```go
func (s *AuthFlowSuite) TestTokenRevocation() {
    swr.Covers(s.T(), "SWR-1510", "FC-1")
    swr.Covers(s.T(), "SWR-1513", "FC-3")
    // ... test body
}
```

Multiple criteria from the same SWR can be passed as variadic args:

```go
swr.Covers(s.T(), "SWR-1519", "FC-1", "FC-3")
```

### Rules

- **One `Covers` call per requirement.** If a test exercises multiple SWRs, emit
  one call per SWR with all its relevant fit criteria.
- **FC IDs are mandatory when the SWR has a Fit Criteria table.** Calling
  `swr.Covers(t, "SWR-1234")` with no criteria emits no trace and is only valid
  for requirements without enumerated fit criteria.
- **Use the real `*testing.T` or `s.T()`** — `swr.Covers` writes structured
  `COVERS swr=... fc=... test=...` lines via `t.Logf`, which the traceability
  pipeline scrapes. These lines only appear with `go test -v`. The signature
  accepts any `testing.TB`, so `*testing.B` works for benchmark-based coverage
  too.
- **Covers calls are cheap; write them generously.** Every test that maps to a
  requirement should declare it. A test without a `Covers` call signals either
  (a) the test verifies internal mechanics not tied to a requirement, or (b) the
  requirement link is missing and should be added.
- **Do not invent SWR or FC IDs.** If the requirement record doesn't exist yet,
  create it under `requirements/swr/` using `_template-req.md` before linking
  the test. A `Covers` reference to a non-existent SWR breaks traceability.

### Which tiers use it

All tiers can emit `Covers` lines. Boundary, contract, and E2E tiers are the
most valuable for traceability because they verify externally-observable
behaviour — the same level at which SWRs are specified. Unit tests that cover
a narrow internal function usually do not need a `Covers` call; unit tests that
verify a requirement-level assertion (input validation, error contract, etc.) do.

### Spec-driven tests

When implementing a spec from `docs/superpowers/specs/`, the spec references
the SWRs it satisfies. Propagate that mapping into the tests:

1. Read the spec's **Requirements** section for the SWR list.
2. Open each referenced `requirements/swr/SWR-XXXX-*.md` and read the Fit
   Criteria table.
3. Write one test per fit criterion (or group related criteria into a single
   test when they share setup), and call `swr.Covers` with the matching IDs.
4. If a fit criterion cannot be verified by an automated test, record that
   in the spec and the requirement file — do not silently skip it.

## Coverage Targets

| Tier | Target |
|------|--------|
| Unit | >80% of non-trivial logic |
| Component | Key integration paths (happy + one error path) |
| Boundary | Every public method of each client |
| E2E | Critical user workflows only |

## Nx Targets

Use `test`, `test:component`, `test:boundary`, or `test:contract` for the selected tier.
Add a package and test selector as shown in [focused local validation](#focused-local-validation).
Use `forge-cli:e2e --testFilter='^TestForgeE2ESuite$/^TestHelp_ExitsZero$'` for a CLI binary test.

## Mocks

All test doubles for interfaces are generated by [mockery](https://vektra.github.io/mockery/)
and live in `mocks/` subdirectories alongside the interface they implement.

- Generate mocks via `scripts/regenerate-mocks.sh` — it drives every `.mockery.yml` in the
  repo so configs cannot drift.
- Instantiate mocks with the generated constructor and pass the test handle
  (`mocks.NewAPI(s.T())`) so expectations are verified on cleanup.
- Set expectations with `.EXPECT()` and matchers (`mock.Anything`, `mock.MatchedBy(...)`).

### Hand-written test doubles are an anti-pattern

Do not write `type fakeXxx struct { ... }` (or `stubXxx`, `mockXxx`) by hand, even if the
file is short, even if it's "just for one test", even if the interface is small.
Hand-written doubles drift silently from the interface they shadow, miss new methods that
should participate in expectation checks, and accumulate into a parallel mock framework
that has to be maintained by hand.

**Wrong — hand-rolled fake colocated with the test:**

```go
type fakeFooClient struct {
    items map[string]Item
}

func (f *fakeFooClient) Get(_ context.Context, id string) (Item, error) { ... }
func (f *fakeFooClient) List(context.Context) ([]Item, error)           { ... }
```

**Right — generated mock for the canonical interface:**

```go
import foomocks "<repo>/<homepkg>/mocks"

func (s *Suite) TestThing() {
    foo := foomocks.NewAPI(s.T())
    foo.EXPECT().Get(mock.Anything, "abc").Return(Item{ID: "abc"}, nil)
    // ...
}
```

If the interface you need to mock does not yet exist or does not yet have a generated mock,
**fix the architecture** before writing the test:

1. Place the interface in its proper architectural layer (repository / gateway / service)
   per the design-principles skill. Hand-rolling a fake in the test file is the same
   layering violation as hand-rolling an adapter in production code — the consumer is
   owning an implementation that belongs in the layer below.
2. Add the layer's package to the appropriate `.mockery.yml` `packages:` block.
3. Run `scripts/regenerate-mocks.sh`.
4. Write the test against the generated mock.

Tests do not get a layering exemption. The mock is how dependency inversion gets enforced
in test code: depend on the layer's interface, substitute its generated double.

## Boundary Test Data Isolation (Postgres)

Boundary suites that touch Postgres **share one database** across nx targets in
Dagger CI. Relying on unique UUIDs per test is **not enough** — rows from a
prior suite or a prior nx target will still be present when your suite runs,
and FK references block cleanup in surprising places.

**Required pattern:** every boundary suite that mutates tenant-scoped tables
declares a `SetupTest()` that calls `pgtest.CleanTenantData(s.T(), s.adminPool)`.
That helper owns the canonical FK-safe list of every table that references
`tenants`, so per-suite drift (suite A breaks because suite B left rows in a
table A doesn't touch) cannot happen. `SetupSuite` owns the pool; `SetupTest`
owns the state.

```go
func (s *StoreSuite) SetupTest() {
    pgtest.CleanTenantData(s.T(), s.adminPool)
}
```

Only fall back to `pgtest.Clean(s.T(), pool, <explicit list>)` for suites that
deliberately clean a narrow, non-tenant subset (e.g., signing keys). Any time
you're tempted to list tenant-scoped tables by hand, extend `CleanTenantData`
instead.

**Why `SetupTest` and not `TearDownTest`:** if a test fails mid-way, `TearDown`
may not run or may leave partial state. `SetupTest` guarantees a clean slate
at the start of the *next* test regardless of how the previous one ended.

**Boundary suites must run sequentially against a shared Postgres.** `SetupTest`
+ `CleanTenantData` works because one suite at a time is mutating the
database. If `nx run-many -c boundary` is allowed to parallelise, two
suites' DELETE/INSERT calls race and every suite sees phantom FK violations.
The Dagger pipeline (`ci/pipeline.TestBoundary`) pins `--parallel=1` for this
reason. Keep that constraint if you touch the CI orchestration — unit and
component tiers can still parallelise freely because they don't share state.

**Why not `TRUNCATE CASCADE`:** it takes `ACCESS EXCLUSIVE` locks that deadlock
when multiple boundary suites share a Postgres instance. `pgtest.Clean` uses
`DELETE` by design.

**Do not clean seeded reference data** (e.g., the permissions catalog,
discovery metadata). Those rows are populated once in `SetupSuite` via a
syncer and downstream triggers depend on them.

The canonical leaf-to-root order lives in `pgtest.CleanTenantData`. When you
add a new table that FK-references `tenants`, append it in the correct
position there — do not reintroduce per-suite lists.

### Avoid UUIDv7 prefix collisions

UUIDv7's first ~8 hex chars are a millisecond timestamp. Two tests created in
the same second share that prefix, so constructs like `slug-"+id[:8]` collide
on unique-constrained columns. Use the **full UUID** in generated slugs,
names, and any unique-constrained string derived from an ID.

### Avoid hardcoded UUIDs in boundary tests

Hardcoded tenant/operator IDs make the test order-dependent — leftover rows
from a prior run collide on unique constraints (`tenants_slug_key`,
`oidc_providers (issuer, client_id)`, etc.) and the failure mode is a
confusing "returned different ID" rather than a clear duplicate-key error.
Generate every fixture UUID with `uuid.NewV7()` per test.

### `pgtest.Clean` logs — it does not fail

`pgtest.Clean` intentionally logs FK errors rather than failing the test, to
tolerate transient races when multiple suites share a Postgres. This means an
FK-ordering bug in your table list will **silently** leave rows behind and
poison the next test. If you see `pgtest.Clean(<table>): ...` in test output,
treat it as a defect and fix the ordering.

## Anti-Patterns to Avoid

- **Global variable injection** (e.g., `git = mock; defer restore`) — prefer constructor injection
  or explicit parameter passing. Global injection is acceptable in existing code but should not
  be introduced in new tests.
- **Retesting internals in boundary tests** — boundary tests should only assert public contract
  behaviour, not implementation details that unit tests already cover.
- **`t.Skip()` without reason** — always pass a descriptive string to `t.Skipf()`.
- **Sharing mutable state between parallel tests** without proper synchronization.
- **Testing the same thing in multiple tiers** — each tier has a distinct purpose; do not duplicate.
- **Relying on unique UUIDs alone for DB isolation** — shared-Postgres boundary suites need
  `SetupTest` + `pgtest.Clean`. UUIDs prevent self-collision, not cross-suite contamination.
- **`TRUNCATE ... CASCADE` in boundary tests** — takes `ACCESS EXCLUSIVE` locks that deadlock
  across concurrent suites sharing a Postgres. Use `pgtest.Clean` (DELETE) instead.
- **Hardcoded UUIDs in boundary fixtures** — collide with leftover state, making failures
  order-dependent. Generate with `uuid.NewV7()` per test.
- **`id[:8]` slug truncation** — UUIDv7's timestamp prefix makes these collide within a second.
  Use the full UUID.
- **Ignoring `pgtest.Clean(...)` log lines** — they signal FK-order bugs that will silently
  poison downstream tests.
