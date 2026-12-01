# Image Sync

Mirror container images from Docker Hub / GCR / GHCR / Quay.io into Aliyun ACR, so mainland China users can pull them reliably.

**Languages:** [English](README.md) · [简体中文](README.zh.md)

---

## Project Overview

`images.txt` is the only user-facing config. Each push to `master` triggers a GitHub Actions workflow that uses `skopeo` to copy every listed image into your ACR instance. Digest comparison makes the run idempotent — unchanged images are skipped. A failing image does not stop the rest: the run syncs everything it can, then exits non-zero with a failure summary. In CI, a per-image result table (✓ synced / ○ skipped / ✗ failed) is written to the workflow run's summary page.

## Problem Statement

From mainland China, pulling images from Docker Hub / GCR / GHCR / Quay.io is unreliable:

- **Timeouts** — Kubernetes and Helm pull requests frequently time out
- **Unstable throughput** — the same pull can take seconds on one day and minutes the next
- **Regional blockage** — some registries are entirely unreachable

CI/CD pipelines depend on `ghcr.io/*` and `quay.io/*` images. When those become unreachable, your entire build breaks.

## Design Decisions

**Why skopeo instead of Docker.**
`skopeo` is a small CLI (~50 MB), has no daemon, and speaks every registry protocol. It's the ideal tool for CI/CD image mirroring.

**Why digest-based sync.**
Each image carries an immutable digest (SHA256). Comparing source and destination digests tells you whether the image has actually changed. The sync is idempotent and never wastes bandwidth. Images synced via the amd64 fallback (see [Troubleshooting](#troubleshooting)) are skipped too: when the top-level digests differ, the script also compares the source's amd64 sub-manifest digest against the destination. Only if skopeo converted the manifest media type during copy do both comparisons miss and the image get re-copied — skopeo dedupes unchanged blobs, so only the manifest is re-uploaded.

**Why `skopeo login` for credentials.**
Both ACR (target) and Docker Hub (optional source) credentials are injected by the workflow via `skopeo login`, which writes to the default authfile (`~/.config/containers/auth.json`). The `sync.sh` script itself is auth-agnostic — it just calls `skopeo copy` and lets skopeo pick up credentials automatically.

**Why no retries in this MVP.**
Retries (exponential backoff, `--retry-times`) would add resilience but also complexity. The MVP keeps the script minimal. If you need retries, add them in a future iteration — the structure allows it.

**Why push-triggered, not scheduled.**
Public repos get unlimited free GitHub Actions minutes; scheduled runs burn quota without need. You pull from the source only when you change `images.txt`, which is the actual signal that a new image should be synced.

**Why `images.txt` format stays unchanged.**
The `namespace|source` format is familiar and simple. Changes would break existing users for no clear benefit.

## Quickstart

### 1. Fork and configure

Fork this repository, then add the required secrets in **Settings → Secrets and variables → Actions**.

### 2. Edit `images.txt`

Add entries in the format `namespace|source_image`:

```
cn-infra|nginx                          # Docker Hub → registry/cn-infra/nginx
cn-infra|quay.io/jetstack/cert-manager  # Quay.io   → registry/cn-infra/cert-manager
cn-infra|gcr.io/k8s-minikube/kicbase    # GCR       → registry/cn-infra/kicbase
```

`#` starts a comment (whole-line or inline after `|`). Blank lines are ignored.

### 3. Push to `master`

```bash
git add images.txt && git commit -m "Add images" && git push
```

After pushing to `master`, GitHub Actions syncs automatically.

### 4. Run locally (optional)

```bash
skopeo login registry.cn-beijing.aliyuncs.com -u <user> -p <password>
bash sync.sh
```

## GitHub Secrets

| Secret | Required | Description |
|---|---|---|
| `ACR_USERNAME` | **Yes** | Aliyun ACR access key |
| `ACR_PASSWORD` | **Yes** | Aliyun ACR password |
| `DOCKERHUB_USERNAME` | No | Docker Hub username |
| `DOCKERHUB_TOKEN` | No | Docker Hub access token |

If `DOCKERHUB_USERNAME` and `DOCKERHUB_TOKEN` are both set, the workflow runs `skopeo login docker.io` and pulls from Docker Hub as an authenticated user (rate limit: 200 pulls / 6h). Otherwise, Docker Hub pulls happen anonymously (rate limit: 100 pulls / 6h per IP). GHCR, GCR, and Quay.io are always pulled anonymously.

## `images.txt` Format

One entry per line, pipe-delimited. Every entry must have a non-empty namespace and source:

```
<namespace>|<source_image>
```

- `<namespace>` — a non-empty string that maps to a subdirectory in your target registry. ACR personal edition supports a **hard limit of 3 namespaces** per instance. `bash sync.sh validate` reports the namespace count but does not enforce this service-side limit — pushing into a 4th namespace fails at sync time.
- `<source_image>` — a Docker reference like `nginx`, `apache/kafka`, `quay.io/jetstack/cert-manager`, or `gcr.io/k8s-minikube/kicbase:v0.0.50`. The destination image name is derived from the basename: `quay.io/jetstack/cert-manager` → `<registry>/<namespace>/cert-manager`.

Rules:

- `#` starts a comment — whole-line or inline after `|`. `sync.sh` strips inline comments via `awk` before parsing.
- Blank lines are ignored. The sync parser silently drops lines with fewer than 2 pipe-separated fields, but `validate` flags a missing `|` as an error — in CI a malformed line fails before any sync.
- Whitespace around the pipe is trimmed automatically.
- Duplicate entries are rejected by `bash sync.sh validate` (exits non-zero, workflow fails).
- Destination collisions are rejected by `bash sync.sh validate`: two sources under the same namespace with the same basename (e.g. `nginx` and `quay.io/foo/nginx`) would map to the same destination and overwrite each other.

## Environment Variables

| Variable | Default | Description |
|---|---|---|
| `REGISTRY` | `registry.cn-beijing.aliyuncs.com` | Target ACR address |

`REGISTRY` is the Beijing ACR endpoint by default. Override it before deploying to another region (e.g. `registry.cn-hangzhou.aliyuncs.com`).

## Running Locally

```bash
# 1. Install skopeo (required)
sudo apt-get install -y skopeo    # Debian/Ubuntu

# 2. Authenticate to ACR
skopeo login registry.cn-beijing.aliyuncs.com -u <user> -p <password>

# 3. (Optional) Authenticate to Docker Hub for authenticated pulls
skopeo login docker.io -u <username> -p <token>

# 4. Run
bash sync.sh

# 5. Or validate only (no network calls)
bash sync.sh validate
```

## Validate Subcommand

`bash sync.sh validate [file]` runs an offline check of `images.txt` (or an alternate manifest file). It does **not** call the network or `skopeo`. It checks:

- Missing `|` delimiter
- Empty namespace or source
- Duplicate entries
- Destination collisions (same namespace + same source basename)

On success it prints the entry count and namespace count. It does **not** enforce ACR's 3-namespace limit — that is a service-side limit which fails at push time.

The workflow runs `bash sync.sh validate` after checkout / dependency install / shellcheck and before any login or copy. Any validation error fails the workflow before an image is touched. `bash sync.sh help` prints usage.

## GitHub Actions Free Tier

Public repos get **unlimited free minutes** on standard GitHub-hosted runners. Cache and artifact storage are separate:

| Item | Public repo (Free plan) | Private repo (Free plan) |
|---|---|---|
| Standard runner minutes | Unlimited (free) | 2,000 / month |
| Artifact storage | 500 MB (shared with GitHub Packages) | 500 MB |
| Cache storage | 10 GB / repo | 10 GB / repo |
| Single job timeout | 6 hours | 6 hours |
| Single workflow timeout | 35 hours | 35 hours |

Source: [GitHub Actions billing](https://docs.github.com/en/billing/concepts/product-billing/github-actions)

This repo uses no artifacts or cache (skopeo pulls directly from source and pushes to ACR), so total cost is zero **as long as the repo stays public**.

**Important**: If you make the repo private, the 2,000 free minutes cover roughly 10 syncs per day (assuming 10 min each). For heavier use, keep the repo public.

## Quotas & Limitations

### Aliyun ACR Personal Edition

The default target (`registry.cn-beijing.aliyuncs.com`) is the **ACR Personal Edition**. Official [specs](https://help.aliyun.com/zh/acr/product-overview/what-is-container-registry):

| Item | Value |
|---|---|
| Namespaces | 3 (hard limit) |
| Public repos | 300 |
| Concurrent builds | 1 |
| Pull QPS | **Not guaranteed** |
| SLA | None |
| VPC access control | No |
| Version immutability | No |
| Auto cleanup | No |
| Network access control / Audit | No |

**Official warning**: ACR Personal Edition has "no SLA commitment and no SLA compensation, with usage limits. Do not use in production."

Additional note: For instances created on or after **2024-09-04**, the `aliyun-acr-credential-helper` component (免密拉取) is not available. Kubernetes deployments must use traditional `imagePullSecret` instead.

### Docker Hub Pull Rate Limits

Docker Hub [rate limits](https://docs.docker.com/docker-hub/download-rate-limit/) are enforced per rolling 6-hour window:

| User type | Pulls / 6h |
|---|---|
| Anonymous (per IPv4 address / IPv6 /64 subnet) | 100 |
| Personal (authenticated) | 200 |
| Team / Pro / Business | Unlimited |

Configure `DOCKERHUB_USERNAME` and `DOCKERHUB_TOKEN` secrets to raise the limit from 100 to 200.

## Troubleshooting

**`429 Too Many Requests` from Docker Hub.**
You hit the anonymous rate limit. Configure `DOCKERHUB_USERNAME` and `DOCKERHUB_TOKEN` secrets, or push again after the 6-hour window resets.

**`401 Unauthorized` when pushing to ACR.**
`ACR_USERNAME` / `ACR_PASSWORD` are missing, expired, or lack push permission. Verify the AccessKey has write access to the target namespace.

**`image not found` on source.**
The source tag doesn't exist or is unreachable. Check the exact reference in your browser first.

**`denied: unknown manifest class for application/vnd.oci.empty.v1+json` when copying a multi-arch image.**
Some source images (e.g. `gitea/gitea`) have manifest lists that include empty placeholder manifests. ACR personal edition rejects the `application/vnd.oci.empty.v1+json` media type. `sync.sh` first tries `skopeo copy -a` (full multi-arch); when that fails it **automatically falls back** to `skopeo copy --override-arch amd64 --override-os linux`, producing a single-arch amd64 image at the same tag. Consequences:

- The destination loses non-amd64 platforms (no arm64). If you need selected platforms instead, the workflow's `ubuntu-latest` runner ships skopeo ≥ 1.13, which supports `--multi-arch=linux/amd64,linux/arm64`.
- Unchanged fallback images are still skipped: when the top-level digests differ, the script compares the source's amd64 sub-manifest digest against the destination. If skopeo converted the manifest media type during copy, both comparisons miss and the manifest is re-uploaded (blobs are deduped, so no wasted bandwidth).

**Namespace limit reached (push error, not a validate error).**
ACR personal edition allows at most 3 namespaces. `validate` only reports the count; pushing into a 4th namespace fails during sync. Consolidate images under fewer namespaces, or upgrade to ACR Enterprise.

**Duplicate entry error (validate error).**
Two lines in `images.txt` resolve to the same `namespace|source`. Remove the duplicate.

## Production Recommendations

- **Use ACR Enterprise, not Personal**, for any workload that isn't a personal experiment. Enterprise adds VPC access control, SLA, security scanning, audit logs, and higher quotas. The default `REGISTRY` in this repo is Personal Edition — override it if you use Enterprise.
- **Keep the repo public.** Public repos get unlimited free GitHub Actions minutes; private repos are capped at 2,000/month.
- **Use authenticated Docker Hub pulls** for anything you care about. Anonymous pulls have a 100/6h limit and can be hit by CI activity from other users on shared IPs.
- **Keep `images.txt` bounded.** Each push re-syncs every entry in the manifest. A manifest with hundreds of images means each push pulls hundreds of images. Split the manifest if needed.
- **Watch ACR storage.** Personal Edition has no auto-cleanup. Old tags accumulate over time.

## License

MIT
