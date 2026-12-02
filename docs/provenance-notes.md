# Provenance notes — how the image was built

An SBOM says **what is inside** an artifact. Provenance says **how it was
made**: which repo, which commit, which workflow, which trigger, which runner.
It is signed by GitHub's own identity, so it cannot be produced by editing a
file afterwards — only by an actual build.

Image under test:

```
ghcr.io/sharsha2/golden-path@sha256:c5fa58647b49352c6a28e457ccf59796202963a185b0c404884a78007522a172
```

## Verifying it

```bash
gh attestation verify "oci://$REF" \
  --repo sharsha2/golden-path-java \
  --signer-workflow sharsha2/golden-path-java/.github/workflows/ci.yml
```

Exit code `0`. Note it prints nothing when stdout is not a terminal, so in a
script **check the exit code, not the output** — a common way to write a
verification step that silently never fails.

What each flag narrows:

| Flag | Rejects |
|---|---|
| `--repo` | attestations from any other repository |
| `--signer-workflow` | attestations made by a *different workflow in the same repo* |
| `--predicate-type` (default `https://slsa.dev/provenance/v1`) | other kinds of statement, e.g. an SBOM attestation |

`--signer-workflow` is the one people leave out. Without it, any workflow in the
repo can vouch for an image — including a new one added in a pull request.

## What the provenance says

`predicateType: https://slsa.dev/provenance/v1`, with two sections.

### buildDefinition — the inputs

| Field | Value |
|---|---|
| buildType | `https://actions.github.io/buildtypes/workflow/v1` |
| **workflow path** | `.github/workflows/ci.yml` |
| **workflow ref** | `refs/heads/main` |
| repository | `https://github.com/sharsha2/golden-path-java` |
| **trigger event** | `push` |
| repository_id | `1426315790` |
| repository_owner_id | `36820319` |
| **runner_environment** | `github-hosted` |
| **source commit** | `fb42dd0cf95eaca7b2a2c320ca218dbcb3884037` |
| source uri | `git+https://github.com/sharsha2/golden-path-java@refs/heads/main` |

### runDetails — the build itself

| Field | Value |
|---|---|
| **builder id** | `https://github.com/sharsha2/golden-path-java/.github/workflows/ci.yml@refs/heads/main` |
| invocation id | `https://github.com/.../actions/runs/46798618600/attempts/1` |

Two fields carry more weight than the rest:

- **`runner_environment: github-hosted`** — proof this was built on GitHub's
  infrastructure, not a laptop or a self-hosted runner someone controls.
- **`repository_id` / `repository_owner_id`** — the immutable numeric IDs, not
  just names. Names can be renamed or re-registered after deletion; these
  cannot. Same identity model as the OIDC subject pinning in `oidc-lab`.

## The question: what if someone pushed an image by hand from their laptop?

**None of these fields would be wrong — there would be no valid provenance at
all.** `gh attestation verify` fails outright.

Verified while the provenance step was still being fixed: querying an image
built before provenance existed returns

```
Error: HTTP 404: Not Found
.../attestations/sha256:8f5012...?predicate_type=https%3A%2F%2Fslsa.dev%2Fprovenance%2Fv1
```

That is the whole point. Provenance cannot be hand-written, because it is signed
by **GitHub's** identity, not the author's. A laptop build has no GitHub OIDC
token to sign with, so the honest options are forge nothing and have no
attestation, or sign with your own identity — which fails `--signer-workflow`
and permanently records the attempt in the public Rekor log.

The fields can only be *missing*, never *faked*.

## SLSA level

This is **SLSA Build Level 2**: a normal workflow on GitHub-hosted runners,
producing signed provenance.

**Build Level 3** additionally requires the build to run in an isolated,
non-forgeable environment — on GitHub that means a **reusable build workflow**,
so the job producing the artifact cannot tamper with its own provenance. Right
now `ci.yml` both builds and attests, which is exactly what L3 separates.

Recorded as a known gap, not a claim.

## Three attestations, three different questions

| What | Question | Signed by |
|---|---|---|
| `cosign sign` | is this from your pipeline? | our workflow's Sigstore identity |
| `cosign attest --type cyclonedx` | what is inside it? | our workflow's Sigstore identity |
| `actions/attest` (SLSA) | how was it built? | **GitHub's identity** |

The last row is the commercially interesting one. The SBOM is *us* asserting
what is inside. Provenance is **GitHub** asserting how we built it — so a client
does not have to take our word about our own build process.
