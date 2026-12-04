# Golden Path Starter (Java)

A small Spring Boot service with a **secure-by-default container and CI pipeline**:
the kind of baseline a platform team gives every new service.

![ci](https://github.com/sharsha2/golden-path-java/actions/workflows/ci.yml/badge.svg)

![Code graph of this repository](docs/graph.svg)

*Four parallel checks feed the image job, which produces a digest. The signature,
SBOM and provenance all attach to that digest, the gate reads all three, and only
then does the deploy run the same digest. An interactive version is in
[`docs/graph.html`](docs/graph.html); `graphify . --code-only` regenerates a
complete one (293 nodes, 23 communities) into `graphify-out/`.*

New here? **[`docs/architecture-graph.md`](docs/architecture-graph.md)** is a map of
the whole repo — what each CI job is for, how the pieces connect, and what is
still missing. There is a tabbed HTML version beside it
(`docs/architecture-graph.html`) if you would rather open it in a browser.

## Where to start

| If you want to... | Read |
|---|---|
| **see the whole repo as a map** | **[`docs/architecture-graph.md`](docs/architecture-graph.md)** — diagrams of the job graph, the trust chain and the gate |
| explore the graph, clicking around | [`docs/graph.html`](docs/graph.html) — open it in a browser |
| see the controls at a glance | [Controls, and the evidence for each](#controls-and-the-evidence-for-each) below |
| understand how it was built up | [How this was built, one layer at a time](#how-this-was-built-one-layer-at-a-time) |
| verify an image yourself | [The four claims](#the-four-claims-and-the-gate-that-enforces-them) |
| see proof the checks reject things | [`docs/signing-notes.md`](docs/signing-notes.md) and [`docs/provenance-notes.md`](docs/provenance-notes.md) |
| see how the image was built | [`docs/provenance-notes.md`](docs/provenance-notes.md) |
| look up a command | [Command reference](#command-reference--every-command-used-and-what-it-means) |
| reproduce it step by step | [Appendix: the long version](#appendix-the-long-version) |
| know what is still missing | [Known gaps](#known-gaps--whats-next) |

---

## Controls, and the evidence for each

| Control | How | Evidence |
|---|---|---|
| Minimal, non-root image | Multi-stage build, distroless Java 21 (debian13), both stages pinned by digest, UID 65532 | `docs/scan-before.txt` vs `docs/scan-after.txt` |
| No stored cloud secrets | GitHub OIDC tokens verified by a custom verifier (main branch only); GHCR push with the job-scoped `GITHUB_TOKEN` | [`scripts/verify_oidc.py`](scripts/verify_oidc.py), job `oidc-lab` |
| Least-privilege CI | Read-only default token, `id-token: write` / `packages: write` only where needed, every action SHA-pinned | [`.github/workflows/ci.yml`](.github/workflows/ci.yml) |
| Vulnerable dependencies blocked | Trivy `fs` + image gates, fail on fixable HIGH/CRITICAL | [PR #3](https://github.com/sharsha2/golden-path-java/pull/3): Log4Shell blocked — `dependency-scan` fails on CVE-2021-44228, `image` skipped |
| Secrets blocked | Gitleaks on full history (`fetch-depth: 0`) | [PR #4](https://github.com/sharsha2/golden-path-java/pull/4): fake AWS key blocked (`aws-access-token` + `generic-api-key`) |
| Workflows audited as code | zizmor on every PR — catches template injection, dangerous triggers, cache poisoning | job `workflow-scan` |
| Results you can act on | Every scan writes a report to the run's **Summary** panel: OS-vs-app split, what is blocking, `pom.xml` line numbers, SBOM breakdown | [`scripts/build-report.sh`](scripts/build-report.sh), [`scripts/dep-report.sh`](scripts/dep-report.sh) |
| Inventory of what shipped | CycloneDX SBOM generated from the scanned image, uploaded per build | artifact `sbom-<sha>` |
| Artifact really came from us | Keyless cosign signature over the **digest**, logged in public Rekor | `cosign verify` — [`docs/signing-notes.md`](docs/signing-notes.md) |
| Inventory is verifiable, not emailed | SBOM **attested** and bound to the digest | `cosign verify-attestation --type cyclonedx` |
| How it was built, signed by GitHub | SLSA build provenance: repo, commit, workflow, trigger, runner | `gh attestation verify` — [`docs/provenance-notes.md`](docs/provenance-notes.md) |
| Nothing unverified deploys | Reusable gate checks all three; `deploy-dev` needs it to pass | Two runs where it refused an image: [unsigned](https://github.com/sharsha2/golden-path-java/actions/runs/47250896924), [by tag](https://github.com/sharsha2/golden-path-java/actions/runs/47250979582) |
| Supply chain hygiene | Dependabot with a 7-day cooldown, SHA-pinned actions, hash-pinned pip installs, OpenSSF Scorecard **5.3 → 6.5** | `.github/dependabot.yml`, `docs/scorecard-before.txt` vs `docs/scorecard-after.txt` |

## Run it

```bash
docker build -t golden-path:local . && docker run --rm -p 8080:8080 golden-path:local
curl localhost:8080/api/hello
kubectl apply -k k8s/overlays/dev
```

## Pipeline shape

```
PR:    test ───────────┐
       dependency-scan ┤   (scan → report → gate)
       secret-scan ────┼─→ image: build → scan → SBOM → report → gate    → never pushes
       workflow-scan ──┘

main:  the same, plus oidc-lab, then:
       image (push to GHCR) → sign (sign + attest SBOM + attest provenance)
                            → verify-gate (signature + SBOM + provenance)
                            → deploy-dev (kind cluster, smoke test)
```

The first four jobs run in parallel; `image` waits on all of them. Within each
scanning job the order is always **scan → report → gate**, so the report survives
a failure (see below).

Three deliberate choices:

- **Scan what you ship.** The gate and the SBOM both run against the built image, not against a guess derived from `pom.xml`.
- **Scan jobs hold no credentials.** Only the final push step on `main` gets `packages: write`. This is the lesson from the March 2026 Trivy and May 2026 TanStack attacks: jobs running third-party code should have nothing worth stealing.
- **`ignore-unfixed: true`** so the gate only fails on things you can actually act on. Unfixable findings are tracked in [`.trivyignore`](.trivyignore) with an owner and a review date, never silenced wholesale.

## Reading the results: reports in the job summary

A pipeline that only says "failed" teaches you nothing. Every scan writes a
README-style report to `$GITHUB_STEP_SUMMARY`, which GitHub renders on the run
page in the **Summary** panel above the job list — not buried in the logs.

Two reports, generated by scripts so they can be run locally too:

Every job writes one, so a run explains itself end to end:

| Report | Job | Built by |
|---|---|---|
| **Tests** | `test` | inline (reads the surefire reports) |
| **Dependency report** | `dependency-scan` | [`scripts/dep-report.sh`](scripts/dep-report.sh) |
| **Secret scan** | `secret-scan` | inline (reads Gitleaks SARIF) |
| **Workflow audit** | `workflow-scan` | [`scripts/zizmor-report.sh`](scripts/zizmor-report.sh) |
| **OIDC identity check** | `oidc-lab` | inline |
| **Build report** | `image` | [`scripts/build-report.sh`](scripts/build-report.sh) |
| Signed / attested / verified / deployed lines | `sign`, `verify-gate`, `deploy-dev` | inline |

### Downloadable artifacts

Three jobs also attach files, under **Artifacts** at the bottom of the run page:

| Artifact | Contains |
|---|---|
| `sbom-<sha>` | the CycloneDX SBOM and the raw Trivy scan JSON |
| `zizmor-<sha>` | the workflow audit as SARIF and as plain text |
| `gitleaks-results.sarif` | the secret scan results |

The Build report carries the image facts (size, UID, pinned base), the
vulnerability count split by **OS vs application**, the table of what is blocking
the build, and an SBOM component breakdown (`pkg:deb` vs `pkg:maven`).

### Three design decisions that matter more than the formatting

**1. Scan once, gate separately.** Every scanner - Trivy on dependencies, Trivy
on the image, and zizmor on the workflows - runs without failing and writes its
results to a file. A later step reads that file and decides pass or fail:

```yaml
- name: Image gate
  run: |
    n=$(jq '[.Results[]?.Vulnerabilities[]?] | length' trivy.json)
    [ "$n" -gt 0 ] && { echo "::error::$n fixable finding(s)"; exit 1; }
```

The report and the verdict therefore read the same file and **cannot disagree**.
It also means the image is scanned once instead of twice.

**2. The report is written BEFORE the gate.** This looks backwards and is the
most important ordering in the file. The gate fails the job, and every step after
a failed step is skipped — so a report placed after it would vanish in exactly
the situation you need it. This was not hypothetical: a zlib CVE failed the gate
on `main`, and because the SBOM step sat after it, that run produced no SBOM and
no report at all.

**3. Findings point at where they came from.** With an important asymmetry:

- **Dependency findings get a line number.** Trivy keeps locations in a
  *separate* `.Results[].Packages[].Locations` array, not on the vulnerability,
  so the script joins them by package name:

  ```
  | Package    | CVE            | Declared at              |
  | log4j-core | CVE-2021-44228 | `pom.xml:35-39` (direct) |
  ```

  Transitive dependencies are marked `_transitive_` — nothing in your file
  declares them, so there is no line to point at, and the fix is different
  (upgrade the parent, or add a managed version).

- **Image findings get no line number, and that is correct.** An image scan
  returns zero `Locations`, because a CVE in `zlib1g` is a *package version
  installed in a layer*, not code anyone wrote — nothing in this repo mentions
  zlib. The locator is the layer digest instead:

  ```
  | zlib1g | CVE-2026-85091 | base OS | `sha256:8072b5a0f795` |
  ```

  That tells you who owns the fix: a `base OS` row means bump the base digest in
  `Dockerfile`; an `application` row means bump `pom.xml`.

### Run the reports locally

They are plain scripts over Trivy JSON, so you do not need CI to see one:

```bash
docker build -t golden-path:ci .
trivy image --format json --severity HIGH,CRITICAL --ignore-unfixed \
  --output trivy.json golden-path:ci
trivy image --format cyclonedx --output sbom.cdx.json golden-path:ci
./scripts/build-report.sh trivy.json sbom.cdx.json golden-path:ci
```

The SBOM and the raw scan JSON are also uploaded as a workflow artifact
(`sbom-<sha>`, 30-day retention) — the **Artifacts** section at the bottom of the
run page. They are deliberately **not** committed: generated output in git grows
the repo on every run and makes every diff noise. See `sbom/` in `.gitignore`.

## How this was built, one layer at a time

Nothing here was built all at once, and that is the point. Each stage fixes one
specific weakness, and you can see the difference it makes before adding the
next. If you are using this repo as a reference, work down this list in order.

```
Stage 1   a plain app                      "it runs"
Stage 2   a hardened container             "it runs with nothing extra"
Stage 3   running on Kubernetes            "it runs where it can be observed"
Stage 4   one definition, many envs        "it runs the same everywhere"
Stage 5   break it on purpose              "failure is a known quantity"
Stage 6   gates in CI                      "bad code cannot get in"
Stage 7   signing and provenance           "its origin is provable"
Stage 8   a gate that blocks deploys       "unproven images do not ship"
```

### Stage 1 — Get it running

A Spring Boot service with one endpoint and health checks. Deliberately boring:
the app is not the lesson.

**Added:** `/api/hello`, liveness and readiness probes, an Actuator allowlist so
only `health` and `info` are exposed.

**Why it matters:** exposing all Actuator endpoints leaks environment variables
and heap dumps. One line prevents it, and it is the most commonly missed Spring
Boot setting.

### Stage 2 — Put it in a small, locked box

Two Dockerfiles, kept side by side so the difference is measurable rather than
asserted.

```
Dockerfile.naive                      Dockerfile
─────────────────────────────         ─────────────────────────────
623 MB                                224 MB
runs as root                          runs as UID 65532
has a shell                           no shell, no package manager
Maven + JDK + ~/.m2 inside            only the jar
3 leaked passwords in the image       none
```

**Added:** a multi-stage build, a distroless base, a numeric non-root user, and
both base images pinned by digest.

**Why it matters:** the build toolchain carried Maven's bundled config file with
example passwords into production. Multi-stage leaves all of it behind. And a
digest, not a tag, means nobody can swap the base image under you.

**What surprised us:** switching to distroless *raised* the CVE count, because
the Debian 12 base lagged on patches and distroless has no package manager to
fix it with. Moving to Debian 13 brought it to zero. "Distroless" does not mean
"no CVEs" — see the honest write-up further down.

### Stage 3 — Run it on Kubernetes

**Added:** a Deployment, a Service, resource requests and limits, and three
probes.

**Why it matters, in the small details:**

- **Memory has a limit, CPU does not.** Exceeding memory gets the container
  killed, so a ceiling protects the node. A CPU limit only causes throttling,
  which on the JVM looks like random latency.
- **A startup probe separate from liveness.** Without it, a slow JVM start gets
  mistaken for a crash and the pod restart-loops forever.
- **`kubectl exec` does not work**, because there is no shell. That is the
  hardening working, and the reason `kubectl debug` exists.

### Stage 4 — One definition, several environments

```
k8s/
├── base/              everything shared
└── overlays/
    ├── dev/           namespace + a different greeting
    └── prod/          namespace + a different greeting + 3 replicas
```

**Added:** Kustomize base and overlays.

**Why it matters:** the same image behaves differently per environment with no
rebuild. Config comes from the environment, not from the artifact. Kustomize
also hashes generated ConfigMaps, so changing a value rolls the pods
automatically — hand-edited ConfigMaps leave pods running stale values.

### Stage 5 — Break it on purpose

**Added:** nothing. This stage is practice.

We pointed the deployment at an image tag that does not exist. **The app never
went down** — the rolling update would not replace a healthy pod with one that
never became ready. Then `kubectl apply` put it back.

**Why it matters:** you cannot trust a recovery path you have never used. This
is also where the troubleshooting order came from:
`get → describe → logs --previous → get events`. See
[`docs/kubectl-cheatsheet.md`](docs/kubectl-cheatsheet.md).

### Stage 6 — Stop bad code getting in

```
pull request
     │
     ├── test              unit tests
     ├── dependency-scan   Trivy on pom.xml      → fails on fixable HIGH/CRITICAL
     ├── secret-scan       Gitleaks, full history
     └── workflow-scan     zizmor on the workflows themselves
              │
              └── image    build → scan the built image → report → gate
```

**Added:** four parallel checks, every action pinned by SHA, a read-only default
token, hash-pinned pip installs, Dependabot with a 7-day cooldown, and a report
written to each run's Summary page.

**Why it matters, and we tested it rather than assuming:**

- A pull request adding **Log4Shell** was blocked. [PR #3](https://github.com/sharsha2/golden-path-java/pull/3)
- A pull request with a **fake AWS key** was *not* blocked at first, because the
  key we used is AWS's published example value and every scanner ignores it. A
  randomly generated key in the same format was caught immediately.
  [PR #4](https://github.com/sharsha2/golden-path-java/pull/4)

That second one is the most useful thing in this repo: **a control you have not
tested is a control you do not have.**

### Stage 7 — Prove where the image came from

Scanning answers *"is it safe?"* It cannot answer *"is it ours?"* Anyone who
gets push access to the registry can publish an image with your name on it.

```
sign job (small, no checkout, holds the signing token)
   │
   ├── cosign sign              →  "this image came from our pipeline"
   ├── cosign attest  (SBOM)    →  "and here is what is inside it"
   └── actions/attest (SLSA)    →  "and here is how it was built"  ← signed by GitHub
```

**Added:** keyless signing, an SBOM attestation, and SLSA build provenance.

**Why keyless matters:** there is no private key anywhere. The signing identity
exists for a few seconds inside the job and is then gone, so there is nothing to
steal, rotate, or lose when someone leaves. Proof of who signed is kept in a
public append-only log (Rekor) that nobody can quietly edit.

**Why signing is its own job:** the image job runs a Maven build full of
third-party code, and anything sharing a job with a signing token can read that
token while the job runs. So the token lives in a tiny job that does almost
nothing and never checks out the repo.

### Stage 8 — Refuse to deploy anything unproven

Producing evidence is not the same as acting on it. Until this stage, the
signatures were real but nothing consulted them.

```
main
  │
  image ──→ sign ──→ verify-gate ──────────────→ deploy-dev
                         │                            │
                         │ 1. signature?              │ pull the SAME digest
                         │ 2. SBOM attestation?       │ load into kind
                         │ 3. SLSA provenance?        │ rollout + smoke test
                         │                            │
                     any failure                      │
                         └──→ deploy-dev never runs ──┘
```

**Added:** [`verify-image.yml`](.github/workflows/verify-image.yml), a reusable
gate, plus a deploy job that depends on it.

**Why it matters:**

- The gate **hard-codes** the identity it trusts. A gate that accepts the
  identity it is meant to check is not a gate.
- It **refuses tags** and only accepts a digest.
- The deploy pulls **the exact digest the gate verified**. Verifying a digest
  then deploying a tag would let someone move that tag in between.

### Where it stops

CI-side enforcement is necessary but not sufficient. Nothing here stops someone
pushing an unsigned image straight into a cluster — that needs admission control
(Kyverno, Ratify, or Sigstore Policy Controller) refusing unsigned images at
deploy time. That, and the remaining gaps, are listed honestly below.

## The four claims, and the gate that enforces them

Scanning asks *"is this safe?"* Signing asks *"is this really ours?"* The
pipeline answers both, and then refuses to deploy anything that fails.

Every image on `main` carries four verifiable claims:

| Claim | Made by | Answers | Verify with |
|---|---|---|---|
| Signature | `cosign sign` | is this from our pipeline? | `cosign verify` |
| SBOM attestation | `cosign attest --type cyclonedx` | what is inside it? | `cosign verify-attestation` |
| SLSA provenance | `actions/attest` | how was it built? | `gh attestation verify` |
| Scan gates | Trivy, Gitleaks, zizmor | was anything known-broken? | the run's Build report |

Note who signs each. The first two are **us** asserting things about our own
artifact. Provenance is signed by **GitHub's** identity, so a client does not
have to take our word about our own build process — see
[`docs/provenance-notes.md`](docs/provenance-notes.md).

### The reusable gate

[`.github/workflows/verify-image.yml`](.github/workflows/verify-image.yml) checks
all three cryptographic claims and is used two ways: `ci.yml` calls it on every
push to `main`, and `workflow_dispatch` lets you run it by hand against any
image. The gate you ship through is the gate you debug with.

Three decisions in it matter more than the YAML:

**1. The trusted identity is hard-coded, not an input.**

```yaml
TRUSTED_IDENTITY: https://github.com/sharsha2/golden-path-java/.github/workflows/ci.yml@refs/heads/main
```

A gate that accepts the identity it should check is not a gate. If this came
from an input, a caller could pass their own identity and "pass" against their
own signature.

**2. It refuses tags outright.**

```yaml
case "$IMAGE" in
  *@sha256:*) echo "OK: pinned by digest" ;;
  *) echo "::error::Image must be referenced by digest"; exit 1 ;;
esac
```

**3. Digest in, digest out.** `deploy-dev` pulls exactly the digest the gate
verified. Deploying a *tag* after verifying a *digest* would reopen a
time-of-check/time-of-use gap — the tag could be moved in between, so you would
verify one image and run another.

### What this buys

`deploy-dev` has `needs: [image, verify-gate]`, so **if any of the three checks
fails, nothing deploys.** On `main` the chain is:

```
image → sign → verify-gate → deploy-dev
```

That is the difference between *producing* evidence and *acting* on it. Until
this gate existed, the signatures were real but nothing consulted them — a lock
on a door nobody checked.

### Verify it yourself

Nothing here needs a key, a secret, or anything from us:

```bash
REF="ghcr.io/sharsha2/golden-path@sha256:<digest from the run summary>"

cosign verify "$REF" \
  --certificate-identity "https://github.com/sharsha2/golden-path-java/.github/workflows/ci.yml@refs/heads/main" \
  --certificate-oidc-issuer "https://token.actions.githubusercontent.com"

cosign verify-attestation "$REF" --type cyclonedx \
  --certificate-identity "https://github.com/sharsha2/golden-path-java/.github/workflows/ci.yml@refs/heads/main" \
  --certificate-oidc-issuer "https://token.actions.githubusercontent.com" \
  | jq -r '.payload' | base64 -d | jq '.predicate.components | length'

gh attestation verify "oci://$REF" --repo sharsha2/golden-path-java \
  --signer-workflow sharsha2/golden-path-java/.github/workflows/ci.yml
```

`gh attestation verify` prints nothing when stdout is not a terminal — **check
the exit code, not the output**, or you will write a check that can never fail.

### Proof these checks actually reject things

A gate that has only ever passed is not a gate, so all three failure modes were
run on purpose and the output recorded.

| What was tried | Result | Written up in |
|---|---|---|
| Right image, **wrong identity** (a branch we don't trust) | fails, exit `1` — `no matching CertificateIdentity found` | [`docs/signing-notes.md`](docs/signing-notes.md) |
| An **unsigned** image (`nginx`, by digest) | fails, exit `10` — `no signatures found`, later checks skipped | [`docs/provenance-notes.md`](docs/provenance-notes.md) |
| Our own image, but by **tag** instead of digest | fails in 4 s at the first step, before cosign is even installed | [`docs/provenance-notes.md`](docs/provenance-notes.md) |

Those are the three things an attacker can try — push something unsigned, sign
it as themselves, or move a tag to different bytes — and each is refused by a
different check. The last two were run against the live
[`verify-image`](.github/workflows/verify-image.yml) workflow:
[47250896924](https://github.com/sharsha2/golden-path-java/actions/runs/47250896924)
and
[47250979582](https://github.com/sharsha2/golden-path-java/actions/runs/47250979582).

### Tool versions, in one place

```yaml
env:
  TRIVY_VERSION: v0.76.2
```

Every action is SHA-pinned (18 of 18). The `version:` and `cosign-release:`
inputs are **release tags, not git refs** — they name a release asset, so a
commit SHA is not a valid value. Integrity is still cryptographic: Trivy's
installer runs `hash_sha256_verify` against the release checksums file.

These versions follow the same **7-day cooldown** as `dependabot.yml`, applied
by hand because Dependabot does not see them. That is why cosign sits at v3.1.5
rather than v3.1.6, and Trivy at v0.76.2 rather than v0.77.0: the newer releases
had been public for less than a week, and neither carried a fix we needed. The
Trivy project itself was compromised in March 2026, which is exactly why a
brand-new scanner release is not a safe default.

## When a control was not working

The secret gate did not work on the first attempt, and that is worth recording.

The standard demo uses `AKIAIOSFODNN7EXAMPLE` — AWS's own published example key.
Committing it proved nothing:

- **GitHub push protection let the push through.**
- **Gitleaks passed the PR.**

Both allowlist AWS's documented example values, which is sensible of them and
useless as a test. Re-running with a randomly generated, never-issued key in the
same format failed the gate immediately, on two rules at once:

```
RuleID: aws-access-token    File: leaked.properties
RuleID: generic-api-key     File: leaked.properties
```

Two lessons. First, scanners have allowlists and blind spots, so **a control you
have not tested is a control you do not have** — the first PR looked like a
working pipeline and was not. Second, once a secret is pushed it is public:
forks, clones and caches may already hold it, so the fix is always to revoke and
rotate, never just to delete the commit.

## Scorecard: 5.3 → 6.5

[OpenSSF Scorecard](https://github.com/ossf/scorecard) grades a repo's security
practices. Before and after are saved in `docs/`.

| Check | Before | After | What changed |
|---|---|---|---|
| License | 0/10 | **10/10** | added `LICENSE` |
| Pinned-Dependencies | 6/10 | **10/10** | digest-pinned both Dockerfiles, hash-pinned every `pip install` |
| Security-Policy | 4/10 | **10/10** | `SECURITY.md` links the advisory form and states scope |
| Branch-Protection | 0/10 | **4/10** | a ruleset on `main`: no force-push, no deletion, PR required, 5 checks required |
| CI-Tests | – | **10/10** | scored once real PRs existed |

Already 10/10 and unchanged: `Token-Permissions`, `Dangerous-Workflow`,
`Dependency-Update-Tool`, `Vulnerabilities`, `Binary-Artifacts`, `Packaging`.

### Why Branch-Protection is 4/10 and not 10/10

This is a deliberate trade-off, not an oversight. Scorecard wants:

- *settings apply to administrators* — **we allow admin bypass on purpose.**
  This is a single-maintainer repo and that is the escape hatch for a hotfix.
- *requires approvers* — GitHub does not let you approve your own pull request,
  so any value above zero would mean **nothing could ever merge here.**
- *codeowners review*, *last push approval* — both need a second person.

Scorecard is written for multi-maintainer projects, where self-bypass really is
a weakness. On a solo repo these three are unachievable without making the repo
unusable. Dropping the bypass and requiring an approver would score roughly 7.5
and make merging impossible, which is the wrong trade.

The remaining zeros are honest: no `SAST` yet (CodeQL is a later project), no
`Fuzzing`, and `Code-Review`, `Contributors` and `Maintained` all need either
other people or more calendar time.

## Deliberately out of scope

- **Image signing and SBOMs:** next project (P2).
- **Pod security hardening and admission policies:** P4.
- **SAST (CodeQL/Semgrep):** not yet.

---

# Appendix: the long version

Everything above is the summary. What follows is the full write-up of the same
stages — every decision, every command, and what went wrong on the way. Read it
if you are reproducing the setup; skip it if the summary was enough.

Where there is an insecure version and a hardened version, both are kept, so the
difference can be measured rather than asserted.

## The application

One HTTP endpoint plus health checks. That's it.

| Endpoint | Returns | Why it exists |
|---|---|---|
| `GET /api/hello` | `{"message":"Hello"}` | Something to prove the app is alive and that config injection works |
| `GET /actuator/health/liveness` | `{"status":"UP"}` | "Is the process healthy?" — Kubernetes restarts the pod if this fails |
| `GET /actuator/health/readiness` | `{"status":"UP"}` | "Can it serve traffic yet?" — Kubernetes withholds traffic until this passes |

The greeting text comes from the `app.greeting` property, which can be
overridden by an environment variable. That one detail is what lets the
Kubernetes stage demonstrate configuration injection.

Key files:

- `src/main/java/dev/lab/goldenpath/HelloController.java` — the endpoint
- `src/main/resources/application.properties` — config, including the actuator allowlist
- `pom.xml` — Spring Boot 4.1.1, Java 21

### A security detail in the config

```properties
management.endpoints.web.exposure.include=health,info
```

Spring Actuator can expose a lot: heap dumps, environment variables, loggers,
thread dumps. Several of those leak secrets or let an attacker change runtime
behaviour. This line is an **allowlist** — only `health` and `info` are
reachable. Everything else stays off. This is the single most commonly
misconfigured thing in a Spring Boot deployment.

---

## Stage 1 — Build and run locally

```sh
./mvnw verify
java -jar target/golden-path-java-0.0.1-SNAPSHOT.jar &
curl -s localhost:8080/api/hello
kill %1
```

> **zsh gotcha:** don't paste trailing `# comments` onto these commands. In an
> interactive zsh, `#` is *not* a comment by default, so the text gets passed
> to the program as arguments and you get confusing errors like
> `Unknown lifecycle phase "#"`. Fix it permanently with:
> `echo 'setopt interactive_comments' >> ~/.zshrc`

---

## Stage 2 — Two Dockerfiles, deliberately different

This is the heart of the lab. The same app is packaged twice.

### `Dockerfile.naive` — how not to do it

```dockerfile
FROM eclipse-temurin:21-jdk    # full JDK, not a JRE
WORKDIR /app
COPY . .                       # copies everything, including junk
RUN ./mvnw -B -q package -DskipTests
CMD ["sh", "-c", "java -jar target/*.jar"]
```

Four problems, all of them common in real projects:

1. **Runs as root.** No `USER` line, so the container's process is root. If
   someone escapes the app, they're root inside the container — and that is the
   starting point for most container escapes.
8. **The build toolchain ships to production.** Maven, the full JDK, a shell, a
   package manager, and the entire `~/.m2` dependency cache all end up in the
   final image. None of it is needed to *run* a jar; all of it is extra attack
   surface.
3. **`COPY . .` copies indiscriminately** — local build output, and anything
   else sitting in the directory. This is how credentials and `.env` files leak
   into images. (`.dockerignore` mitigates it, but the pattern is still wrong.)
4. **Scanning finds leaked passwords** — see below.

### `Dockerfile` — the hardened version

Two stages. The first builds, the second only runs.

```dockerfile
# Stage 1: build (thrown away)
FROM maven:3.9-eclipse-temurin-21 AS build
COPY pom.xml .
RUN mvn -B -q dependency:go-offline   # cached layer: deps change rarely
COPY src ./src
RUN mvn -B -q package -DskipTests

# Stage 2: runtime (this is what ships)
FROM gcr.io/distroless/java21-debian13:nonroot@sha256:128bd878...
COPY --from=build /src/target/*.jar /app/app.jar
USER 65532:65532
ENTRYPOINT ["/usr/bin/java", "-XX:MaxRAMPercentage=75", "-jar", "/app/app.jar"]
```

What each decision buys you:

- **Multi-stage build** — only the finished jar crosses into stage 2. Maven,
  the compiler, and the dependency cache are left behind in a discarded layer.
- **Distroless base** — a JRE and its libraries, nothing else. No shell, no
  package manager, no `curl`. An attacker who gets code execution has no tools
  to pivot with, and can't `apt-get install` any.
- **`COPY pom.xml` before `COPY src`** — dependencies are downloaded in their
  own layer, which Docker caches. Changing your source code doesn't re-download
  the internet.
- **Pinned by digest (`@sha256:...`)** — not just `:nonroot`. Tags are mutable;
  whoever controls the registry can change what `:nonroot` points to. A digest
  is the image's content hash, so the build is reproducible and can't be swapped
  under you. This is a real supply-chain control.
- **Numeric UID (`65532:65532`), not a name** — Kubernetes enforces
  `runAsNonRoot` by checking the UID. It *cannot* resolve a username like
  `nonroot` into a number, so a name-based `USER` can fail that check. Always
  use digits here.
- **`-XX:MaxRAMPercentage=75`** — tells the JVM to size its heap against the
  *container's* memory limit, leaving headroom for non-heap memory. Without it a
  JVM can get OOM-killed by the kernel while believing it's within budget.

> If you ever see `invalid reference format` with `PASTE_DIGEST_HERE` in the
> message, the digest placeholder was never filled in. Get the real one with:
> `docker buildx imagetools inspect gcr.io/distroless/java21-debian13:nonroot`
> and use the **top-level index digest** so the build still works on both arm64
> and amd64.

### Measuring the difference

```sh
docker build -f Dockerfile.naive -t golden-path:naive .
docker build -t golden-path:0.1.0 .

trivy image --severity HIGH,CRITICAL --quiet golden-path:naive  | tee docs/scan-before.txt
trivy image --severity HIGH,CRITICAL --quiet golden-path:0.1.0  | tee docs/scan-after.txt

docker image ls golden-path --format '{{.Tag}}  {{.Size}}'
docker inspect golden-path:0.1.0 --format 'User: "{{.Config.User}}"'
docker run --rm --entrypoint sh golden-path:0.1.0 || echo "No shell inside - good"
```

Results, saved in `docs/`:

| | naive | hardened (0.1.0) |
|---|---|---|
| Image size | 623 MB | **224 MB** |
| Runs as | root (`""`) | **`65532:65532`** |
| Shell available | yes | **no** |
| Leaked secrets found | **3** | **0** |

The 3 secrets in the naive image are hardcoded passwords in Maven's bundled
`conf/settings.xml` (`proxyuser`, `repouser`). They're only there because the
build toolchain shipped to production — exactly the thing multi-stage fixes.

### Be honest about the scan numbers

**OS CVEs went up, from 0 to 16 — and this was later fixed by changing base image.**
Worth understanding, because the first attempt looked like a regression:

- The naive image is based on Ubuntu 26.04, which currently has 0 known
  HIGH/CRITICAL CVEs in its installed packages.
- The distroless image is based on Debian 12, which has 15 HIGH + 1 CRITICAL
  across `libexpat1`, `libuuid1`, `liblcms2-2`, and `zlib1g`. The `zlib1g`
  CRITICAL is marked `will_not_fix` upstream.

So **"distroless" does not mean "no CVEs."** It means a far smaller attack
surface, no shell, and no tools for an attacker to use. Those are different
properties from a CVE count, and a scanner only measures the latter.

**Resolution:** when Stage 6 added a Trivy image gate, those 10 *fixable* HIGH
findings would have failed the build — and distroless has no package manager, so
you cannot patch them yourself. Switching the base to
`gcr.io/distroless/java21-debian13:nonroot` scans **completely clean (0
findings)**, so the Dockerfile now pins debian13. The lesson: when a base image
lags on security updates, the fix is to change base image, not to add
exceptions.

**Also unchanged: 8 CVEs in the application's own dependencies** — 3 CRITICAL in
`tomcat-embed-core` 11.0.24 (authentication and security-constraint bypasses)
and 5 HIGH in `jackson-core` / `jackson-databind` 3.1.5. No Dockerfile change
can fix these; they need a dependency upgrade. **For a service actually exposed
to traffic, these matter more than any of the OS findings above.**

---

## Stage 3 — Deploy to Kubernetes

### Set up a throwaway cluster

```sh
kind create cluster --name lab
kubectl cluster-info --context kind-lab
kubectl get pods -A                      # all system pods should be Running
```

`kind` runs Kubernetes nodes as Docker containers. It's disposable — break it
and run `kind delete cluster --name lab`.

### Load the image (do not skip this)

```sh
docker build -t golden-path:0.1.0 .
kind load docker-image golden-path:0.1.0 --name lab
```

**A kind cluster cannot see your local Docker images.** It has its own
container runtime. Without `kind load`, the pod tries to pull `golden-path:0.1.0`
from Docker Hub, fails, and you get `ErrImagePull` / `pull access denied`. That
error message sounds like an auth problem but actually means "this image isn't
here and isn't public."

### What's in `k8s/base/`

Three files, applied together with Kustomize.

**`deployment.yaml`** — how to run the container:

- **`image: golden-path:0.1.0` + `imagePullPolicy: IfNotPresent`** — use the
  locally loaded image, don't try the registry.
- **Config from a ConfigMap** — `APP_GREETING` is injected as an env var.
  Spring relaxed binding maps `APP_GREETING` onto the `app.greeting` property
  automatically, so the same image behaves differently per environment without
  a rebuild. **This is why the app reads its greeting from config.**
- **A fake secret from a Secret** — `DB_PASSWORD` shows the injection
  *mechanism*. The app never reads it; it's there to demonstrate the wiring.
- **Resource requests and limits:**
  ```yaml
  requests: { cpu: 100m, memory: 256Mi }
  limits:   { memory: 512Mi }           # note: no CPU limit
  ```
  `requests` is what the scheduler reserves; `limits` is the hard ceiling.
  **Memory has a limit but CPU deliberately does not** — exceeding a memory
  limit gets the container OOM-killed, so a ceiling protects the node, whereas a
  CPU limit causes *throttling*, which on the JVM shows up as mysterious latency
  spikes and slow startup. Reserve CPU, cap memory.
- **Three probes, each with a different job:**

  | Probe | Asks | On failure |
  |---|---|---|
  | `startupProbe` | "has it finished booting?" | keeps waiting (up to 60s here) |
  | `livenessProbe` | "is it still healthy?" | restarts the pod |
  | `readinessProbe` | "can it take traffic?" | removes it from the Service |

  The `startupProbe` matters for the JVM specifically. Without it you'd need a
  long `initialDelaySeconds` on the liveness probe, and a slow start would get
  the pod killed in a restart loop before it ever came up.

**`service.yaml`** — a stable address. Pods come and go with changing IPs; the
Service gives one name that load-balances to whatever matches the label
selector. Here `port: 80` (what clients call) maps to `targetPort: http`, the
*named* port from the Deployment — so if the container port ever changes, the
name still resolves and nothing breaks.

**`kustomization.yaml`** — ties it together and generates the ConfigMap and
Secret from literals. Kustomize appends a **content hash** to their names:

```
golden-path-config  →  golden-path-config-kd4fm6d4mc
```

and rewrites the Deployment's references to match. This is a genuinely useful
trick: change a config value and the hash changes, which changes the Deployment,
which **triggers a rolling restart automatically**. Edit a ConfigMap by hand and
your pods keep running with the old values until something restarts them.

### Deploy and verify

```sh
kubectl apply -k k8s/base
kubectl rollout status deploy/golden-path
kubectl get pods -l app.kubernetes.io/name=golden-path

kubectl port-forward svc/golden-path 18080:80 &
curl -s localhost:18080/api/hello                       # {"message":"Hello from base"}
curl -s localhost:18080/actuator/health/readiness        # {"status":"UP"}
kill %1
```

Confirmed working: the pod reaches `1/1 Running`, and the greeting comes back as
**`Hello from base`** — not the `Hello` baked into the jar. That difference is
the proof that ConfigMap injection is actually taking effect.

```sh
kubectl exec <pod> -- id
# error: "id": executable file not found in $PATH
```

That failure is **the distroless hardening working as intended**. There are no
binaries to run, so there's no interactive debugging — and equally, nothing for
an attacker to use. The tradeoff is real: you debug through logs, metrics, and
ephemeral debug containers (`kubectl debug`) instead of shelling in.

To confirm the UID without a shell, ask the runtime:

```sh
kubectl get pod <pod> -o jsonpath='{.status.containerStatuses[0].containerID}'
docker exec lab-control-plane crictl inspect <id> | grep uid
# "uid": 65532
```

---

## Stage 4 — Environments with Kustomize overlays

Stage 3 deployed `k8s/base` directly. But a real service runs in several
environments that differ in small ways — namespace, replica count, config
values, resource sizing. You do **not** want a copy of the YAML per
environment; they drift and nobody notices.

Kustomize solves this with a **base + overlays** model: one shared definition
plus a small patch per environment.

```
k8s/
├── base/              the shared, environment-agnostic definition
└── overlays/
    └── dev/           only what makes dev different
```

### What's in `k8s/overlays/dev/`

Two small files. Note how little there is — that's the point.

**`namespace.yaml`** — declares the namespace to deploy into:

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: golden-path-dev
```

A namespace is a logical partition of the cluster. It gives you a boundary for
names (two environments can both have a Service called `golden-path`), and more
importantly a boundary for **RBAC, quotas, and NetworkPolicy**. Putting each
environment in its own namespace is the groundwork for restricting them later.

**`kustomization.yaml`** — the actual patch:

```yaml
namespace: golden-path-dev          # 1. force everything into this namespace
resources:
  - namespace.yaml
  - ../../base                      # 2. inherit the whole base
configMapGenerator:
  - name: golden-path-config
    behavior: merge                 # 3. patch the base ConfigMap, don't replace it
    literals:
      - APP_GREETING=Hello from DEV
```

Three things worth understanding:

1. **`namespace: golden-path-dev`** — Kustomize stamps this onto *every*
   resource it renders. You don't annotate each file, and you can't forget one.
2. **`resources: ../../base`** — the overlay pulls in the base by path. The base
   is never edited or copied; it's included. Fix a probe in the base and every
   environment inherits the fix.
3. **`behavior: merge`** — this is the key flag. The options are:

   | `behavior` | Effect |
   |---|---|
   | `merge` | keep the base's keys, override only the ones you list |
   | `replace` | throw away the base's keys entirely |
   | `create` | make a new ConfigMap (error if it already exists) |

   With `merge`, dev overrides `APP_GREETING` and inherits every other key the
   base might add later. With `replace`, adding a key to the base would silently
   **not** reach dev — a classic way to get a config bug that only appears in
   one environment.

### Render before you apply

```sh
kubectl kustomize k8s/overlays/dev
```

This prints the final YAML **without touching the cluster**. Get in the habit of
running it first — it's how you confirm a patch did what you meant. Comparing
base against dev shows exactly what the overlay changed:

| | base | dev overlay |
|---|---|---|
| Namespace | *(none — lands in `default`)* | `golden-path-dev` |
| `APP_GREETING` | `Hello from base` | `Hello from DEV` |
| ConfigMap name | `golden-path-config-kd4fm6d4mc` | `golden-path-config-62fh57569h` |
| Secret name | `golden-path-secret-c76g2f2mdd` | `golden-path-secret-c76g2f2mdd` |
| Image, probes, resources | — | **unchanged, inherited** |

Look closely at the last two rows, because they demonstrate something useful:

- The **ConfigMap hash changed** (`kd4fm6d4mc` → `62fh57569h`) because its
  contents changed.
- The **Secret hash is identical** (`c76g2f2mdd`) because the overlay didn't
  touch it.

The hash is a content hash, so **only the things you actually changed trigger a
rolling restart.** Editing the dev greeting restarts the pod; the Secret, being
byte-identical, doesn't force anything.

### Deploy dev

```sh
kubectl apply -k k8s/overlays/dev
kubectl get pods -A
kubectl -n golden-path-dev rollout status deploy/golden-path
kubectl -n golden-path-dev get pods,svc

kubectl -n golden-path-dev port-forward svc/golden-path 8080:80 &
curl -s localhost:8080/api/hello        # {"message":"Hello from DEV"}
kill %1
```

Confirmed working: the pod runs `1/1` in `golden-path-dev`, the Service gets a
ClusterIP, and the greeting comes back **`Hello from DEV`**.

That string is the whole proof of the exercise. The jar has `Hello` compiled
into it. The base overlay says `Hello from base`. Dev says `Hello from DEV`.
**Same image, three different behaviours, zero rebuilds.** That is what
separates configuration from code, and it's why the twelve-factor rule says
config lives in the environment.

### Adding a second environment: `k8s/overlays/prod/`

Prod is the same shape as dev, plus one new idea:

```yaml
namespace: golden-path-prod
resources:
  - namespace.yaml
  - ../../base
replicas:                    # <- new
  - name: golden-path
    count: 3
configMapGenerator:
  - name: golden-path-config
    behavior: merge
    literals:
      - APP_GREETING=Hello from PROD
```

**`replicas:`** is a built-in Kustomize *transformer*, not a hand-written patch.
You name a Deployment and a count, and Kustomize rewrites `spec.replicas` for
you. That matters because replica count is exactly the kind of thing that
differs per environment and that you don't want to express as a fragile YAML
patch. Dev stays at the base's 1; prod gets 3.

Three replicas isn't arbitrary: it means the Deployment can lose a pod (or drain
a node) and still serve traffic, and it lets a rolling update replace pods one at
a time without ever dropping to zero.

### Diffing two environments

This is the single most useful Kustomize habit:

```sh
diff <(kubectl kustomize k8s/overlays/dev) <(kubectl kustomize k8s/overlays/prod)
```

`<(...)` is **process substitution** — the shell runs each command and hands its
output to `diff` as if it were a file. Nothing is written to disk and nothing
touches the cluster.

The real output showed exactly five differences, which is the ideal result:

```diff
-  name: golden-path-dev              →  golden-path-prod        (namespace)
-  APP_GREETING: Hello from DEV       →  Hello from PROD         (config value)
-  name: golden-path-config-62fh57569h → golden-path-config-k9cfh567kf  (hash)
-  replicas: 1                        →  replicas: 3             (scale)
```

Everything else — image, probes, resource requests and limits, the Service, the
Secret — is byte-identical. **That's the proof the overlays aren't drifting.**
If this diff ever grows surprising entries, an overlay has started
reimplementing the base instead of patching it.

Note again that the **Secret hash is the same in both** (`c76g2f2mdd`) while the
**ConfigMap hash differs**. Only the generator you actually overrode changes.

### Deploy prod alongside dev

```sh
kubectl apply -k k8s/overlays/prod
kubectl -n golden-path-prod get pods
```

Verified: 3 pods `1/1 Running` in `golden-path-prod`, while dev's single pod
keeps running untouched in `golden-path-dev`. Two environments, two namespaces,
one base, one image.

---

## Stage 5 — Troubleshooting, drift, and self-healing

Deploying is the easy part. This stage is about what you do when something is
wrong, and what happens when the cluster stops matching Git.

Set a variable first so you're not retyping the namespace:

```sh
NS=golden-path-dev
kubectl -n $NS get pods
```

### The debugging order

There's a fixed sequence, captured in [`docs/kubectl-cheatsheet.md`](docs/kubectl-cheatsheet.md):

```
get  →  describe (read Events)  →  logs (--previous)  →  get events  →  exec
```

| Command | What it tells you |
|---|---|
| `kubectl -n $NS get pods` | The `STATUS` column, which names the failure class |
| `kubectl -n $NS describe pod -l app.kubernetes.io/name=golden-path` | **The Events at the bottom** — scheduling, image pulls, probe failures. The highest-value output in all of kubectl |
| `kubectl -n $NS logs deploy/golden-path` | What the app itself said |
| `kubectl -n $NS logs deploy/golden-path --previous` | Logs from the **crashed** container, before it restarted. Essential for `CrashLoopBackOff`, because the running container is a fresh one with no history |
| `kubectl -n $NS get events --sort-by=.lastTimestamp` | Namespace-wide timeline. Sorting matters — unsorted event output is near-useless |

The cheat sheet maps each `STATUS` to its usual cause: `ImagePullBackOff` →
wrong tag or registry auth; `CrashLoopBackOff` → app crash or bad config;
`CreateContainerConfigError` → a missing ConfigMap/Secret key; `Running` but
`0/1 Ready` → probe path or port wrong; `Pending` → nothing can schedule it;
`OOMKilled` → memory limit too low, or a JVM heap that isn't container-aware.

### Four commands that failed, and why

These are worth keeping, because each failure teaches something real.

**1. `kubectl debug --target golden-path` → `targetContainerName: Not found`**

```
The Pod "golden-path-56ccbb7679-8985d" is invalid:
spec.ephemeralContainers[0].targetContainerName: Not found: "golden-path"
```

`--target` takes the **container** name, not the pod or app name. In
[`k8s/base/deployment.yaml`](k8s/base/deployment.yaml) the container is called
`app`:

```yaml
containers:
  - name: app          # <- this is what --target needs
```

So the working form is:

```sh
kubectl -n $NS debug -it <pod> --image=busybox --target=app
```

Check the name with
`kubectl -n $NS get pod <pod> -o jsonpath='{.spec.containers[*].name}'`.
This command matters more than usual here: because the image is distroless,
`kubectl debug` is the *only* way to get a shell near the app.

**2. `... | tail -25   # Events at the bottom` → `tail: #: No such file or directory`**

The zsh comment trap again, for the third time in this lab. `#` isn't a comment
in interactive zsh, so `tail` received `#`, `Events`, `at`, `the`, `bottom` as
**filenames**. Fix it permanently:

```sh
echo 'setopt interactive_comments' >> ~/.zshrc
```

**3. `logs --previous` → `previous terminated container "app" ... not found`**

This isn't a broken command — it's the correct answer. `--previous` only works
if a container has actually died and been replaced. Nothing had crashed, so
there was no previous container to show. **Seeing this error is good news.**

(The first attempt also failed with `POD or TYPE/NAME is a required argument`,
because the trailing `# logs of the crashed container` comment consumed the
argument — the same `#` problem.)

**4. `kubectl get secret <name-from-above>` → `no such file or directory`**

The placeholder was pasted literally. In zsh, `<name>` is **redirection
syntax**, so the shell tried to read a file called `name-from-above`. Substitute
the real value, or better, avoid the copy step entirely:

```sh
SECRET=$(kubectl -n $NS get secret -o name | grep golden-path-secret)
kubectl -n $NS get $SECRET -o jsonpath='{.data.DB_PASSWORD}' | base64 -d; echo
# not-a-real-password
```

**That output is the security lesson.** Any value in a Kubernetes Secret can be
read back in plain text by anyone with `get secret` permission —
`base64` is encoding, not encryption. Secrets are *not* secret by default; they
need encryption at rest, RBAC that actually restricts `get secret`, and ideally
an external secret manager.

### The drift experiment

This is the most instructive thing in the stage. Deliberately break the
deployment by pointing it at an image tag that doesn't exist:

```sh
kubectl -n $NS set image deploy/golden-path app=golden-path:9.9.9
kubectl -n $NS get pods
```

`set image` is an **imperative** change — it edits the live cluster directly,
bypassing Git entirely. This is how real drift happens: someone fixes something
by hand at 2am and never tells anyone.

The result is the interesting part:

```
NAME                           READY   STATUS    RESTARTS   AGE
golden-path-56ccbb7679-8985d   1/1     Running   0          12m
```

**The app never went down.** A rolling update creates the new pod *before*
removing the old one. The new pod couldn't pull `9.9.9`, so it never became
Ready, so the old pod was never terminated. Kubernetes refused to complete a
rollout into a broken state. Two correct behaviours in your Deployment made that
work: the `readinessProbe` (nothing joins the Service until it's healthy) and the
default rolling-update strategy.

You can see both ReplicaSets side by side:

```sh
kubectl -n $NS get rs
# golden-path-556fccb879   0   0   0    # the broken 9.9.9 attempt, scaled to zero
# golden-path-56ccbb7679   1   1   1    # the original, still serving
```

### Self-healing: re-apply the desired state

```sh
kubectl apply -k k8s/overlays/dev
```

```
deployment.apps/golden-path configured     <- the only thing that changed
configmap/... unchanged
secret/... unchanged
service/... unchanged
namespace/... unchanged
```

The drift is gone and the image is back to `0.1.0`. Note the output: everything
already matching says `unchanged`, and only the drifted Deployment says
`configured`. `apply` is **declarative** — it reconciles toward the file rather
than issuing a change, which is why running it repeatedly is safe and why it's
the foundation of GitOps.

Verified afterwards: the dev pod is still `56ccbb7679-8985d` with `0` restarts
and its original age. **The bad rollout caused zero downtime and zero restarts.**

### Rolling back

The failed ReplicaSet is kept, not deleted, which is what makes rollback
instant:

```sh
kubectl -n $NS rollout history deploy/golden-path   # revisions 2, 3
kubectl -n $NS rollout undo deploy/golden-path      # back one revision
```

`rollout undo` is the right tool during an incident — it's fast and needs no
Git access. But it reintroduces drift: the cluster now disagrees with your repo.
**Roll back to stop the bleeding, then fix the manifests so `apply` agrees.**

---

## Known gaps / what's next

Honest list of what this repo does *not* yet do:

1. **No admission control in a real cluster.** `verify-gate` enforces signatures
   *in CI* before `deploy-dev` runs, which closes the loop for this pipeline. It
   does **not** stop someone pushing straight to a cluster: that needs Kyverno,
   Ratify or Sigstore Policy Controller rejecting unsigned images at admission.
   CI-side enforcement is necessary, not sufficient.
2. **No `securityContext` in the Deployment.** The image is hardened, but
   Kubernetes isn't being told to enforce it. The pod happens to run as 65532
   because the *image* says so — nothing would stop a future image change from
   running as root. The manifest should assert it:
   ```yaml
   securityContext:
     runAsNonRoot: true
     runAsUser: 65532
     allowPrivilegeEscalation: false
     readOnlyRootFilesystem: true
     capabilities: { drop: ["ALL"] }
   ```
   Defence in depth: the image declares intent, the cluster enforces it.
   Neither overlay adds it, so **no environment currently enforces non-root** —
   not even prod.
3. **Digest pins age, and only a build notices.** Fixed by bumping Spring Boot
   4.1.1 → 4.1.2 (cleared 8 CVEs, 3 of them CRITICAL in Tomcat) and the base
   image to debian13 — but the underlying issue is permanent. A pinned digest
   buys reproducibility and protection from tag hijacking at the cost of
   freezing you on a base that ages: `CVE-2026-85091` (zlib) appeared weeks
   after the pin was taken and failed the gate on `main` through no change of
   mine. Dependabot's `docker` ecosystem exists to open that PR, but the gate
   noticed first. Pins need active maintenance; that is the deal.
4. **Prod isn't meaningfully different from dev.** `k8s/overlays/prod/` sets
   `replicas: 3` and a greeting, but a real prod overlay would also raise
   resource requests, add a PodDisruptionBudget, set anti-affinity so replicas
   land on different nodes, and enforce the `securityContext` above. Right now
   "prod" is dev with more pods.
5. **No NetworkPolicy.** By default every pod can talk to every other pod.
6. **No Pod Security Admission / admission control** to reject root containers
   at the cluster level.
7. **The Secret is only base64-encoded, not encrypted.** Kubernetes Secrets are
   not secret at rest by default — anyone with API read access can decode them.
8. **Branch protection is written but not applied.**
   [`scripts/create-ruleset.sh`](scripts/create-ruleset.sh) holds the ruleset as
   code; until it runs, `main` accepts direct pushes and Scorecard's
   `Branch-Protection` stays at 0/10. It deliberately could not be applied
   earlier: a required status check that has never reported once leaves every PR
   waiting on a check that never arrives.

---

## Command reference — every command used, and what it means

Grouped by tool. Read the "why" column; the commands are easy to copy and hard
to understand.

### Maven (build the Java app)

| Command | What it means |
|---|---|
| `./mvnw` | The **Maven wrapper** — a script that downloads the exact Maven version this project expects. Using `./mvnw` instead of a system `mvn` means everyone builds with identical tooling. |
| `./mvnw verify` | Compile, run tests, package the jar, run any checks. `verify` is the last phase before installing, so it's the "is this good?" command. |
| `-q` | Quiet. Suppresses Maven's INFO chatter so you only see warnings, errors, and test output. |
| `-B` | Batch mode. No ANSI colours, never prompts for input — correct inside Docker builds and CI, where there's no human to answer. |
| `-DskipTests` | Skip tests. Used **in the Dockerfile only**, because tests already ran in `./mvnw verify` on your machine. Don't use this as a habit locally. |
| `mvn dependency:go-offline` | Pre-download every dependency. Its only purpose is to create a cacheable Docker layer so later builds don't re-download the internet. |
| `mvn package` | Compile and produce the jar in `target/`. Stops short of `verify`. |

### Running the jar

| Command | What it means |
|---|---|
| `java -jar target/*.jar` | Run the packaged app. Spring Boot produces a "fat jar" with every dependency inside, so no classpath wrangling. |
| `-XX:MaxRAMPercentage=75` | Size the JVM heap at 75% of **the container's** memory limit rather than the host's RAM. Essential in Kubernetes; the remaining 25% covers non-heap memory (metaspace, threads, native buffers). |
| `java -jar ... &` | The `&` runs it in the background so you get your prompt back. |
| `kill %1` | Kill background job 1 — the thing you just started with `&`. `%1` is a *job* number, not a process ID. |

### Shell / zsh

| Command | What it means |
|---|---|
| `curl -s <url>` | Fetch a URL. `-s` is silent: no progress meter, so the response is clean enough to read or pipe. |
| `-f` | Fail silently on HTTP errors, returning a non-zero exit code. Makes `curl` usable in `if` tests and wait loops. |
| `\| tee file.txt` | Print to the screen **and** write to a file at the same time. Used so the trivy scans are both visible and saved to `docs/`. |
| `mkdir -p docs` | Create the directory, and don't error if it already exists. The `-p` is what makes it safe to re-run. |
| `setopt interactive_comments` | **Fixes a real trap in this lab.** By default, interactive zsh does *not* treat `#` as a comment, so a pasted trailing comment becomes program arguments. This is what produced `Unknown lifecycle phase "#"` and `error: no such object: #`. |
| `NS=golden-path-dev` then `-n $NS` | A shell variable so you stop retyping the namespace — and stop accidentally operating on the wrong one. |
| `diff <(cmd1) <(cmd2)` | **Process substitution.** The shell runs each command and feeds its output to `diff` as a pseudo-file. Nothing hits disk. This is how you compare two rendered overlays. |
| `base64 -d` | Decode base64. Kubernetes stores Secret values this way, so this is all it takes to read one. |
| `cmd \| tail -25` | Show the last 25 lines — used to jump straight to the **Events** block at the bottom of `describe` output. |
| `<name>` pasted literally | **Not a placeholder to zsh** — `<` is input redirection, so you get `no such file or directory`. Substitute the real value or capture it into a variable. |

### Docker (build and inspect images)

| Command | What it means |
|---|---|
| `docker build -t name:tag .` | Build an image from the `Dockerfile` in `.` and label it. The `.` is the **build context** — the files sent to the builder, filtered by `.dockerignore`. |
| `-f Dockerfile.naive` | Use a specific Dockerfile instead of the default `Dockerfile`. How both versions coexist in one repo. |
| `docker run --rm -d -p 8080:8080 --name gp img` | Run a container. `--rm` deletes it on exit (no clutter), `-d` detaches, `-p host:container` maps the port, `--name` gives it a handle. |
| `docker run --rm --entrypoint sh img` | Override the entrypoint to try to get a shell. **Used here as a security test** — on the hardened image it fails, which is the desired result. |
| `docker image ls name --format '...'` | List images with a Go template, so you get just the columns you want (used for the size comparison). |
| `docker inspect img --format 'User: "{{.Config.User}}"'` | Read image metadata. An **empty** user means the container runs as **root** — the single most important thing to check about an image. |
| `docker exec <container> <cmd>` | Run a command inside a *running* container. Used to look inside the kind node. |
| `docker context ls` | Show which Docker daemon the CLI talks to. **Critical on this machine**, which has both Docker Desktop and OrbStack; the starred row is active. |
| `docker buildx imagetools inspect <image>` | Inspect an image in a registry *without pulling it*. How you get the real `sha256:` digest to pin. |
| `--platform linux/arm64 --provenance=false` | Build for one architecture and skip attestation metadata. Produces a plain single-arch image, which avoids `kind load` problems with manifest lists. |

### Trivy (vulnerability and secret scanning)

| Command | What it means |
|---|---|
| `trivy image <image>` | Scan an image: OS packages, application dependencies, and hardcoded secrets. |
| `--severity HIGH,CRITICAL` | Report only what's worth acting on. Without it you drown in LOW/MEDIUM noise. |
| `--quiet` | Suppress progress bars and DB-update chatter, so the piped output is clean. |

Reading the results:

- **`Status: fixed`** — a patched version exists. Upgrade and the finding goes away. These are the actionable ones.
- **`Status: affected`** — vulnerable, with no fix released yet.
- **`Status: will_not_fix`** — upstream has decided not to patch it. Your options are accept the risk, change base image, or remove the package.

### kind (local Kubernetes)

| Command | What it means |
|---|---|
| `kind create cluster --name lab` | Create a cluster whose **nodes are Docker containers**. Fast and completely disposable. |
| `kind delete cluster --name lab` | Destroy it. The whole point of kind: break things freely, then reset. |
| `kind get clusters` | List clusters. Useful because it's easy to accumulate several and forget. |
| `kind load docker-image img --name lab` | **Copy a local image into the cluster's own runtime.** Skip this and you get `ErrImagePull` / `pull access denied`, because the cluster has a *separate* image store and will try Docker Hub instead. |

### kubectl — inspecting

| Command | What it means |
|---|---|
| `kubectl version` | Client and server versions. If the server line answers, you're talking to a live cluster — but check *which* one. |
| `kubectl config current-context` | **Which cluster is about to change?** Worth running before anything destructive, especially with more than one cluster configured. |
| `kubectl config get-contexts` | List every cluster kubectl knows about. |
| `kubectl cluster-info` | Control-plane and CoreDNS endpoints — a quick "is the cluster answering?" |
| `kubectl get nodes` | List nodes and their `Ready` status. |
| `kubectl get pods -A` | Pods in **all** namespaces (`-A` = `--all-namespaces`). Without it you only see the current namespace, which is the usual reason a pod seems "missing". Note: `-a` is **not** valid and errors — it's `-A`. |
| `kubectl -n <ns> get pods,svc` | Query several resource types at once, scoped to a namespace. `-n` is required for anything outside `default`. |
| `kubectl get pods -l key=value` | Filter by **label**. Labels are how Kubernetes groups things; a Service finds its pods the same way. |
| `kubectl get pod <p> -o wide` | Extra columns — pod IP and which node it landed on. |
| `kubectl get ... -o jsonpath='{...}'` | Extract one exact field for scripting, instead of eyeballing YAML. |
| `kubectl describe pod <p>` | Full detail plus the **event log** — the first place to look when a pod won't start. |
| `kubectl logs <p>` | The container's stdout/stderr. With distroless images this is your primary debugging tool, since you can't shell in. |

### kubectl — applying and operating

| Command | What it means |
|---|---|
| `kubectl kustomize <dir>` | Render the final YAML and print it. **Touches nothing.** Always do this before applying a new overlay. |
| `kubectl apply -k <dir>` | Build the kustomization *and* apply it. The `-k` is what makes it Kustomize-aware rather than a plain file apply. |
| `kubectl delete -k <dir>` | Remove everything that kustomization created. Clean teardown. |
| `kubectl apply -f <file>` | Apply plain YAML, no Kustomize. |
| `kubectl rollout status deploy/<name>` | **Block until the rollout finishes or fails.** This is how you turn a deploy into something scriptable instead of polling `get pods` by hand. |
| `kubectl rollout restart deploy/<name>` | Force new pods without changing the spec — e.g. to pick up a hand-edited ConfigMap. |
| `kubectl port-forward svc/<name> 8080:80 &` | Tunnel a local port to a Service inside the cluster. The format is `local:remote`. Lets you `curl` a `ClusterIP` Service that has no external address. |
| `kubectl exec <pod> -- <cmd>` | Run a command inside a pod. **Fails on distroless** — there are no binaries. That failure is the hardening working. |
| `kubectl debug -it <pod> --image=busybox --target=app` | Attach a temporary container with real tools to a running pod — the supported way to debug distroless images. `--target` is the **container** name (`app` here), not the pod or app name. |
| `kubectl set image deploy/<d> <container>=<image>` | Imperatively change the image on the live cluster. Useful for experiments; **this is also how drift happens**, since it bypasses your manifests. |
| `kubectl rollout history deploy/<d>` | List revisions. Old ReplicaSets are retained, which is what makes rollback instant. |
| `kubectl rollout undo deploy/<d>` | Roll back one revision. Fast during an incident, but it reintroduces drift from Git. |
| `kubectl get rs` | List ReplicaSets. Shows a failed rollout scaled to `0` next to the healthy one still serving. |
| `kubectl get events --sort-by=.lastTimestamp` | Namespace-wide event timeline. **Always sort** — unsorted event output is effectively unreadable. |
| `kubectl logs deploy/<d> --previous` | Logs from the **crashed** container, not the running replacement. The key command for `CrashLoopBackOff`. Errors if nothing has crashed — which is good news. |
| `kubectl get secret <s> -o jsonpath='{.data.KEY}' \| base64 -d` | Decode a Secret value. **A security lesson, not a trick:** anyone with `get secret` reads plaintext. base64 is encoding, not encryption. |

### Reports and SBOM

| Command | What it means |
|---|---|
| `trivy image --format json --output trivy.json <img>` | Machine-readable scan. The reports and the gate both read this, so they cannot disagree. |
| `trivy image --format cyclonedx --output sbom.cdx.json <img>` | Generate an SBOM. **Note:** `--format cyclonedx` *disables* vulnerability scanning — the SBOM is a pure inventory, with no CVE data. |
| `./scripts/build-report.sh trivy.json sbom.cdx.json <img>` | Render the image + SBOM report as Markdown on stdout. In CI it is redirected into `$GITHUB_STEP_SUMMARY`. |
| `./scripts/dep-report.sh trivy-fs.json` | Render the dependency report, including `pom.xml:35-39` locations for direct dependencies. |
| `./scripts/sbom-find.sh <library> <sbom...>` | Look one library up across several SBOMs — useful for comparing Trivy's output against Syft's. |
| `>> "$GITHUB_STEP_SUMMARY"` | Append Markdown to the job summary. This is what puts a report on the run page instead of in the logs. |
| `gh run download <id> -n sbom-<sha>` | Pull a run's SBOM artifact down locally. |
| `jq '[.Results[]?.Vulnerabilities[]?] \| length'` | Count findings in Trivy JSON — the whole gate, once the scan has already run. |
| `./scripts/create-ruleset.sh` | Apply branch protection via the API. Run it only **after** one fully green pipeline, or required checks will never resolve. |

### Git

| Command | What it means |
|---|---|
| `git status --short` | Compact view: `M` = modified, `??` = untracked. |
| `git checkout <file>` | Discard local changes to a file and restore it from the last commit. |
| `git log --oneline` | One line per commit — quick history. |
| `git ls-files` | Everything Git is actually tracking. Good for spotting files you meant to commit but didn't. |

---

## Local setup gotchas

Four things that waste an afternoon if you do not know them.

- **More than one container runtime.** Docker Desktop, OrbStack, Colima and
  Podman can all provide `docker`. Check which daemon is actually in use with
  `docker context ls` — the starred row wins. `kind load` pushes from the
  *active* daemon, so switching context midway puts the image somewhere the
  cluster cannot see it.
- **More than one Kubernetes context.** Some runtimes ship their own cluster
  alongside any `kind` cluster you create. Confirm with
  `kubectl config current-context` before debugging a deployment that appears
  to be missing — it is usually in the other cluster.
- **Three places pin the Java version**, and they must agree: `java.version` in
  `pom.xml`, the builder image, and the distroless runtime image. Bumping one
  alone gives `release version N not supported`.
- **Multi-arch builds** produce a manifest list plus attestations, which can
  trip up `kind load`. If it fails, build single-platform:
  `docker build --platform linux/arm64 --provenance=false -t golden-path:ci .`

## Layout

```
├── src/                     Spring Boot app (one endpoint + health)
├── pom.xml                  Spring Boot 4.1.2, Java 21
├── Dockerfile.naive         the insecure version, for comparison
├── Dockerfile               multi-stage, distroless, non-root, digest-pinned
├── .dockerignore            keeps target/, .git/, .env out of the build context
├── .github/
│   ├── workflows/ci.yml     test, dependency-scan, secret-scan, workflow-scan, oidc-lab, image
│   └── dependabot.yml       maven + actions + docker, 7-day cooldown
├── requirements/            hash-pinned pip deps (--require-hashes)
│   ├── zizmor.txt
│   └── oidc.txt
├── scripts/
│   ├── verify_oidc.py       validates an OIDC token like a cloud provider would
│   ├── build-report.sh      image + SBOM report -> job summary
│   ├── dep-report.sh        dependency report with pom.xml line numbers
│   ├── sbom-find.sh         look a library up across several SBOMs
│   └── create-ruleset.sh    branch protection as code
├── SECURITY.md              private reporting, scope
├── LICENSE                  MIT
├── k8s/
│   ├── base/                shared, environment-agnostic definition
│   │   ├── deployment.yaml      container spec, probes, resources, config injection
│   │   ├── service.yaml         stable in-cluster address
│   │   └── kustomization.yaml   ConfigMap + Secret generators with hash suffixes
│   └── overlays/
│       ├── dev/             only what makes dev different
│       │   ├── namespace.yaml      the golden-path-dev namespace
│       │   └── kustomization.yaml  namespace + merged APP_GREETING
│       └── prod/            same, plus replicas: 3
│           ├── namespace.yaml
│           └── kustomization.yaml
└── docs/
    ├── scan-before.txt         trivy output for the naive image
    ├── scan-after.txt          trivy output for the hardened image
    ├── scorecard-before.txt    OpenSSF Scorecard baseline (5.3)
    ├── scorecard-after.txt     after the fixes (6.2)
    └── kubectl-cheatsheet.md   STATUS → cause → first command, for triage
```

`sbom/` is gitignored: SBOMs are build output, published as workflow artifacts
rather than committed.
