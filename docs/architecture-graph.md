# What this repo does, as a map

A living map of the repository: what it is, how the pieces connect, and what
each one is for. Diagrams render on GitHub.

![Code graph](graph.svg)

An interactive version of this graph is [`graph.html`](graph.html) — click a node
to read what it is for. `graphify . --code-only` regenerates a complete graph
(293 nodes, 23 named communities) into `graphify-out/`, which is gitignored
because it is build output.

There is a tabbed version of this page at
[`architecture-graph.html`](architecture-graph.html) — same content, grouped
into Overview / Pipeline / Trust / The gate / Files / Status. Open it in a
browser; GitHub shows HTML as source rather than rendering it.

Keep this current. When a job, script or control is added, update the graph and
the status table at the bottom in the same commit.

> Graph verified against Graphify's index of commit `4776366`: 78 nodes, 96
> edges. The job dependencies and `uses:` edges below are read from the graph,
> not from memory.

---

## In one paragraph

A small Spring Boot service with one endpoint, used as a working example of a
**secure software supply chain**. The app is deliberately boring. The point is
everything around it: the container is minimal and runs as a non-root user, CI
blocks vulnerable dependencies and leaked secrets, every published image is
signed and carries both an inventory and a build record, and nothing deploys
unless all of that verifies.

---

## The pipeline, as it really is

Arrows are `needs:` dependencies. A job starts only when everything pointing
into it has passed.

```mermaid
flowchart LR
  subgraph checks["run in parallel"]
    T["test"]
    D["dependency-scan"]
    S["secret-scan"]
    W["workflow-scan"]
  end

  O["oidc-lab<br/><i>main only</i>"]

  T --> IMG["image<br/>build · scan · push"]
  D --> IMG
  S --> IMG
  W --> IMG

  IMG --> SIGN["sign<br/>signature · SBOM · provenance"]
  IMG --> GATE
  SIGN --> GATE["verify-gate<br/><i>reusable workflow</i>"]
  IMG --> DEP["deploy-dev<br/>kind + smoke test"]
  GATE --> DEP

  classDef gate stroke-width:3px
  class GATE gate
```

| Job | Line | What it is for |
|---|---|---|
| `test` | `ci.yml:25` | Unit tests. Reports per-class results. |
| `dependency-scan` | `ci.yml:54` | Trivy over `pom.xml`. Names the exact line a bad dependency is declared on. |
| `secret-scan` | `ci.yml:95` | Gitleaks over **full history**, because a secret deleted later is still leaked. |
| `workflow-scan` | `ci.yml:132` | zizmor audits the workflows themselves. |
| `oidc-lab` | `ci.yml:169` | Proves our CI identity is what a cloud provider would accept. Not in anyone's `needs:` on purpose — it is skipped on pull requests, and a skipped dependency would skip the image scan with it. |
| `image` | `ci.yml:213` | Builds, scans, reports, gates, then pushes to GHCR on main only. |
| `sign` | `ci.yml:296` | Signs the digest, attests the SBOM, attaches SLSA provenance. Small job, no checkout. |
| `verify-gate` | `ci.yml:396` | Calls the reusable verify workflow. |
| `deploy-dev` | `ci.yml:411` | Deploys the verified digest to a throwaway cluster and smoke-tests it. |

**Why `oidc-lab` floats free of the graph** is the kind of thing that is obvious
only once it has bitten someone. It runs on pushes to main only. If it were in
`image`'s `needs:`, then on a pull request it would be skipped, and a skipped
dependency skips everything downstream — so the image would never be scanned on
a PR at all.

---

## The digest is the hub

Everything the pipeline produces attaches to one thing: the image digest. This
is why a tag is refused everywhere in the chain — a tag would let the thing you
verified and the thing you run drift apart.

```mermaid
flowchart TB
  SRC["src/"] --> DIG
  POM["pom.xml"] --> DIG
  DF["Dockerfile"] --> DIG

  DIG["image@sha256:...<br/><b>the digest</b>"]

  DIG --> SIG["signature<br/><i>who made it</i>"]
  DIG --> SBOM["SBOM attestation<br/><i>what is inside</i>"]
  DIG --> PROV["SLSA provenance<br/><i>how it was built</i>"]

  SIG --> V["verify-image.yml"]
  SBOM --> V
  PROV --> V

  V --> DEPL["deploy-dev<br/>pulls this same digest"]
  DEPL --> K8S["k8s/overlays/dev"]

  classDef hub stroke-width:3px
  class DIG hub
```

The three claims answer different questions, and **provenance is signed by
GitHub rather than by us** — so someone else does not have to take our word
about our own build process.

---

## The gate, in order

```mermaid
flowchart TB
  IN["an image reference"] --> Q1{"pinned by<br/>digest?"}
  Q1 -- no --> R1["reject<br/>a tag can be moved"]
  Q1 -- yes --> Q2{"signature from<br/>our workflow?"}
  Q2 -- no --> R2["reject<br/>unsigned, or signed by someone else"]
  Q2 -- yes --> Q3{"SBOM<br/>attested?"}
  Q3 -- no --> R3["reject<br/>no verifiable inventory"]
  Q3 -- yes --> Q4{"provenance from<br/>our repo?"}
  Q4 -- no --> R4["reject<br/>no proof of how it was built"]
  Q4 -- yes --> OK["deploy this exact digest"]
```

Cheapest check first: the tag check costs four seconds and runs before cosign is
even installed. Checks after a failure are **skipped**, not evaluated, so no
later check can accidentally rescue a bad image.

The identity the gate trusts is **written into `verify-image.yml`, not passed
in**. A gate that accepts the identity it is supposed to check is not a gate.

---

## Which job runs which script

```mermaid
flowchart LR
  D["dependency-scan"] --> DR["scripts/dep-report.sh"]
  W["workflow-scan"] --> ZR["scripts/zizmor-report.sh"]
  I["image"] --> BR["scripts/build-report.sh"]
  O["oidc-lab"] --> VO["scripts/verify_oidc.py"]
```

Every scanner follows the same three-step shape:

```
scan (never fails)  →  write a readable report  →  gate on the result file
```

Two reasons it is built that way. The report and the gate read the **same file**,
so they can never disagree. And the report is written **before** the gate, so a
failing build still explains itself — steps after a failed step never run.

Other scripts: `scripts/create-ruleset.sh` sets up branch protection as code,
and `scripts/sbom-find.sh` looks one library up across several SBOMs.

---

## Pinned third-party actions

Every action is pinned to a commit SHA, never a tag, because a tag can be moved
to point at different code. This is not theoretical: in March 2026 attackers
force-pushed tags on `trivy-action`, and workflows referencing it by tag ran
code that stole runner secrets.

| Action | Used by |
|---|---|
| `actions/checkout` | test, dependency-scan, secret-scan, workflow-scan, oidc-lab, image, deploy-dev |
| `actions/setup-java` | test, dependency-scan |
| `actions/setup-python` | workflow-scan, oidc-lab |
| `actions/upload-artifact` | workflow-scan, image |
| `aquasecurity/trivy-action` | dependency-scan, image, sign |
| `gitleaks/gitleaks-action` | secret-scan |
| `sigstore/cosign-installer` | sign, verify |
| `actions/attest` | sign |
| `helm/kind-action` | deploy-dev |

`TRIVY_VERSION` and `cosign-release` are **release tags, not commit SHAs** — they
name a downloadable binary, so a SHA would not resolve. The installers verify
the download against the release checksums instead. Both follow the same 7-day
cooldown as `dependabot.yml`, applied by hand because Dependabot does not see
them.

---

## Where to find the evidence

| Looking for | Where |
|---|---|
| Reports for a run | the **Summary** panel on the run page, not the logs |
| SBOM and raw scan JSON | run **Artifacts** → `sbom-<sha>` |
| Workflow audit | run **Artifacts** → `zizmor-<sha>` |
| Proof the signing checks reject things | [`signing-notes.md`](signing-notes.md) |
| Proof the gate refuses images | [`provenance-notes.md`](provenance-notes.md) |
| Container hardening, before and after | [`scan-before.txt`](scan-before.txt) vs [`scan-after.txt`](scan-after.txt) |
| Security-practice score | [`scorecard-before.txt`](scorecard-before.txt) vs [`scorecard-after.txt`](scorecard-after.txt) |
| What to run when a pod misbehaves | [`kubectl-cheatsheet.md`](kubectl-cheatsheet.md) |

---

## Status

Update this table with the change, in the same commit.

| Control | State | Where |
|---|---|---|
| Non-root distroless image, digest-pinned | done | `Dockerfile` |
| Dependency, secret and workflow scanning | done | `ci.yml` |
| Reports on every job | done | `scripts/*-report.sh` |
| Keyless signature | done | `sign` |
| SBOM attestation | done | `sign` |
| SLSA provenance (Build L2) | done | `sign` |
| Verify gate blocking deploys | done | `verify-image.yml` |
| Branch protection | done | `scripts/create-ruleset.sh` |
| **Admission control in a cluster** | **not done** | needs Kyverno / Ratify |
| **`securityContext` on the Deployment** | **not done** | `k8s/base/deployment.yaml` |
| **SAST (CodeQL)** | **not done** | — |
| **SLSA Build L3** | **not done** | needs a reusable build workflow |
| **NetworkPolicy** | **not done** | — |
| **Encrypted Secrets at rest** | **not done** | — |

The gate enforces verification **in CI**. It does not stop someone applying an
unsigned image straight to a cluster — that is what admission control is for,
and it is the most useful thing left to add.

---

## Regenerating this map

The graph is indexed per commit, so it can go stale. To check it against the
current code:

```
graph_stats                 node and edge counts, and the commit indexed
graphify_rank_files         which files answer a question
graphify_node <job>         a job's dependencies and the actions it uses
graphify_file_neighbors     every job defined in a workflow file
```

If `graph_stats` reports a commit older than `git rev-parse HEAD`, read the
current file rather than trusting the graph.
