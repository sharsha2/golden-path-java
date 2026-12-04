# Signing notes — proving the check actually rejects things

A verification command that only ever passes is not a control; it is decoration.
These are the negative tests, run from a laptop against the real published
image, with the real error output.

Image under test (signed **and** SBOM-attested by `ci.yml` on `main`):

```
ghcr.io/sharsha2/golden-path@sha256:d88c8abff7ddf96c23327a0753d781501f45fe2e4ccd5090dc79595111eeda1e
build: commit 3d28ee23ee3c9cec24a7f9d34b1efbb714527cc2, run 45922552307
```

## Positive control — it passes when it should

```bash
cosign verify-attestation "$REF" --type cyclonedx \
  --certificate-identity "https://github.com/sharsha2/golden-path-java/.github/workflows/ci.yml@refs/heads/main" \
  --certificate-oidc-issuer "https://token.actions.githubusercontent.com" \
  | jq -r '.payload' | base64 -d | jq '.predicate.components | length'
```

```
69
```

69 components, cryptographically bound to that digest. Without this control the
two failures below would prove nothing — a command that always fails is just as
useless as one that always passes.

## Test 1 — right image, wrong identity

Pretend a client only trusts a `release` branch. The image is genuinely signed,
by a genuine Sigstore certificate, logged in Rekor — just not by the identity
being asked for.

```bash
cosign verify "$REF" \
  --certificate-identity "https://github.com/sharsha2/golden-path-java/.github/workflows/ci.yml@refs/heads/release" \
  --certificate-oidc-issuer "https://token.actions.githubusercontent.com"
```

**Result: fails, exit code 1**

```
Error: no matching attestations: failed to verify certificate identity:
no matching CertificateIdentity found, last error:
expected SAN value "https://github.com/sharsha2/golden-path-java/.github/workflows/ci.yml@refs/heads/release",
got "https://github.com/sharsha2/golden-path-java/.github/workflows/ci.yml@refs/heads/main"
```

The error names both sides: what was demanded, and what was actually there.

This is the **same lesson as the OIDC verifier** in `scripts/verify_oidc.py`: a cryptographically
valid credential presented by the wrong subject must still be refused. The
signature here is real. The certificate chains to Fulcio. The Rekor entry
exists. None of that matters, because identity did not match.

It is also why `--certificate-identity` and `--certificate-oidc-issuer` are not
optional extras. Drop them and `cosign verify` only proves *somebody* signed
it — which an attacker signing with their own identity satisfies perfectly.

## Test 2 — an image nobody signed

Apply the same rules to a public image that was never signed by this pipeline.

```bash
NGINX=$(crane digest nginx:latest)   # sha256:6a3df739b6312289e87d70947d900669c1b3087474ece5814b9c01bbf2e6dde3
cosign verify "docker.io/library/nginx@$NGINX" \
  --certificate-identity "https://github.com/sharsha2/golden-path-java/.github/workflows/ci.yml@refs/heads/main" \
  --certificate-oidc-issuer "https://token.actions.githubusercontent.com"
```

**Result: fails, exit code 10**

```
Error: no signatures found
```

Default-deny, which is the correct posture: an unsigned artifact is refused, not
waved through. Note this is nginx — a perfectly legitimate, widely used image.
"Rejected" means *"not built by this pipeline"*, not *"malicious"*.

## The two failures are different, and the difference matters

| Test | Meaning | Exit code | Error |
|---|---|---|---|
| 1 | signed, but by the wrong identity | `1` | `no matching CertificateIdentity found` |
| 2 | not signed at all | `10` | `no signatures found` |

Distinct exit codes mean a deployment gate can tell these apart. "Someone signed
this but not who we trust" is a possible attack; "nothing signed this" is
usually a misconfiguration or an unsigned third-party image. Worth different
alerts.

## What this proves for a client

An attacker who steals registry credentials and pushes a malicious image faces a
choice, and both branches lose:

- **Don't sign it** → Test 2. `no signatures found`.
- **Sign it with their own identity** → Test 1. The certificate is valid and the
  identity is wrong, so it is refused and the attacker's identity is now
  permanently recorded in the public Rekor log.

That is the real value: not that signing makes an image good, but that
**possession of the registry is no longer sufficient to get code into
production.**

## Caveat

These checks prove **origin, not quality**. A signed image built from vulnerable
code verifies perfectly. The scanning gates in `ci.yml` cover that; signing and
scanning answer different questions, and a complete delivery needs both.
