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

---

# Proving the gate blocks

A gate that has only ever passed is not a gate. Both runs below were dispatched
by hand against the live `verify-image` workflow, and both failed on purpose.

## Test 1 — an image our pipeline did not build

```bash
NGINX="docker.io/library/nginx@$(crane digest nginx:latest)"
gh workflow run verify-image.yml -f image="$NGINX"
```

Target: `docker.io/library/nginx@sha256:6a3df739b6312289e87d70947d900669c1b3087474ece5814b9c01bbf2e6dde3`
Run: [47250896924](https://github.com/sharsha2/golden-path-java/actions/runs/47250896924)

**Result: failure, exit code 10**

```
success  Refuse anything that is not pinned by digest   <- a digest was given, so this passed
success  cosign-installer
success  Log in to GHCR
failure  1/3 Signature from our pipeline                <- Error: no signatures found
skipped  2/3 SBOM attestation from our pipeline
skipped  3/3 SLSA provenance from our repo and workflow
skipped  Summary
```

Two things worth noticing. The first check to need a *cryptographic* answer is
the one that failed, and everything after it was **skipped** rather than
evaluated — so there is no path where a later check accidentally rescues an
unsigned image.

And note what nginx is: a perfectly legitimate, widely trusted image.
"Rejected" here means *"not built by us"*, not *"malicious"*. A gate that
accepted it because it looks reputable would be worthless.

## Test 2 — a tag instead of a digest

```bash
gh workflow run verify-image.yml -f image="ghcr.io/sharsha2/golden-path:latest"
```

Run: [47250979582](https://github.com/sharsha2/golden-path-java/actions/runs/47250979582)

**Result: failure, exit code 1, in 4 seconds**

```
Error: Image must be referenced by digest (name@sha256:...), not by tag
```

This one is interesting because of *where* it failed: the very first step, before
cosign was even installed. That is deliberate. A tag is a mutable pointer, so
verifying a tag and then deploying it leaves a window where the tag is moved in
between — you would verify one image and run another. Refusing tags at the front
door closes that window instead of trying to manage it.

Note this is our *own* repository and a real image. Being ours is not enough;
it has to be named in a way that cannot change underneath us.

## What the two failures prove together

An attacker who gets push access to the registry has two options, and both lose:

| Attempt | Blocked by | Exit |
|---|---|---|
| Push an unsigned image | `1/3 Signature` — no signature from our identity | 10 |
| Push and sign with *their* identity | `1/3 Signature` — identity mismatch (see [`signing-notes.md`](signing-notes.md)) | 1 |
| Move a tag to a different image | step 1 — tags refused outright | 1 |

So the gate does not ask "is this image good?" — it asks "did *our* pipeline
produce *these exact bytes*?" Everything else is refused by default, which is
the only safe direction for a default to point.
