# AGENTS.md

Repo purpose: one-shot tool that mirrors container images from Docker Hub / GCR / GHCR / Quay.io into Aliyun ACR via GitHub Actions. No app code — just `sync.sh`, `images.txt`, and `.github/workflows/sync.yml`.

## Toolchain

- Only dependency is `skopeo` (installed by the workflow; locally you must install + `skopeo login` before running).
- No build, test, formatter, codegen. Don't look for them — they don't exist.
- `shellcheck` runs on every push as a step inside `.github/workflows/sync.yml` (installed together with skopeo). Run it locally before pushing if you have it installed.
- Do not add a package manager, CI matrix, or new toolchain.

## Triggers

- Only push to `master` (`.github/workflows/sync.yml`). No schedule, no manual dispatch.
- `concurrency.group: sync-images` prevents overlapping runs, but `cancel-in-progress` is NOT set — later pushes wait for the current one to finish rather than cancelling it.
- Secrets `ACR_USERNAME` / `ACR_PASSWORD` must exist in repo Settings. `DOCKERHUB_USERNAME` / `DOCKERHUB_TOKEN` are optional; if both are set, workflow runs `skopeo login docker.io` and pulls as authenticated user (200/6h). Otherwise anonymous (100/6h per IP).

## `sync.sh` subcommands

```bash
bash sync.sh              # run the sync (digest comparison + copy)
bash sync.sh validate     # offline manifest check, no network, no skopeo
bash sync.sh validate foo.txt  # validate an alternate manifest file
bash sync.sh help         # usage (also -h / --help); unknown args exit 2
```

- `validate` runs in the workflow after checkout / install / shellcheck and **before any login or copy**. It rejects: missing `|` delimiter, empty namespace or source, duplicate entries, and destination collisions (two sources whose basename maps to the same `<namespace>/<name>`, e.g. `ns|nginx` + `ns|quay.io/foo/nginx`). Optional file argument defaults to `images.txt`.
- `validate` reports the namespace count but does **NOT** enforce ACR personal edition's 3-namespace limit — a 4th namespace passes validate and fails at push time. (Older READMEs claimed otherwise; that was wrong.)
- `validate` uses a single `awk` pass over `images.txt`. The sync path reads the same file with `awk` to filter comments/whitespace, then iterates sequentially in bash (no `xargs`, no parallelism).
- The sync loop does NOT stop on a failed image: it counts failures, syncs the rest, prints a failure summary to stderr, and exits 1 at the end. Partial success is normal.

## `images.txt` format (easy to get wrong)

- One entry per line, delimiter is a **pipe**: `<namespace>|<source_image>` (e.g. `cn-infra|quay.io/jetstack/cert-manager`). Every entry needs a namespace — a blank one is silently dropped by the awk filter in `sync.sh`.
- `#` starts a comment (both whole-line and inline after `|`, stripped by `sync.sh`); blank lines are ignored. The sync path silently drops lines with `< 2` fields, but `validate` flags a missing `|` as an error — so in CI a malformed line fails before sync.
- Whitespace around the pipe is trimmed automatically — no need to strip it in the file.
- Missing entries are silently not synced; typos in the source image produce a workflow failure with the skopeo error, not a validate warning.

## Running locally

```bash
skopeo login registry.cn-beijing.aliyuncs.com -u <user> -p <password>
bash sync.sh
```

- Env vars: `REGISTRY` (default `registry.cn-beijing.aliyuncs.com`, Beijing region — override before pushing elsewhere).
- `skopeo copy -a` is used to preserve multi-arch manifests. ACR personal edition rejects `application/vnd.oci.empty.v1+json` empty manifest entries that some upstream manifest lists include (e.g. `gitea/gitea`). For those, `sync.sh` falls back to `skopeo copy --override-arch amd64 --override-os linux`, producing a single-arch image on the destination at the same tag.
- `sync.sh` uses two-stage digest comparison: first source digest vs destination digest; if they differ, it also compares the source's **amd64 sub-manifest digest** (`skopeo inspect --override-arch amd64 --override-os linux`) against the destination, so images previously synced via the amd64 fallback are skipped too. There is no `--force` flag — altering the source digest is the only way to re-push.
- **Remaining caveat**: if skopeo converts the manifest media type during copy (source OCI → destination Docker v2s2 or similar), the destination digest differs from both source digests and the image is re-copied every run. Skopeo dedupes unchanged blobs, so only the manifest is re-uploaded.
- When `GITHUB_STEP_SUMMARY` is set (GitHub Actions), `sync.sh` appends a Markdown result table (per-image ✓/○/✗ + source/dest) and a failure count to the run summary page. Locally the variable is unset and this is a no-op.

## Conventions

- **Bash 3.2 gotcha (macOS local runs)**: a variable immediately followed by a full-width CJK character (e.g. `$dest（`) is misparsed by bash 3.2 under `C.UTF-8` — the multibyte byte gets glued into the variable name and `set -u` aborts. Always brace such variables: `${dest}（`. CI's bash 5 is unaffected, but local macOS runs are not.
- Enabling/disabling an image is done by commenting/uncommenting its line in `images.txt` (most entries are parked as comments); only active lines sync. Keep the section headers (`## cn-base`, `### cn-infra`, `### lzhui`) intact.
- Commit messages and docs are in Chinese; keep that style when editing `images.txt` comments. The README is split into `README.md` (English) and `README.zh.md` (Chinese) — both must be kept in sync when behavior changes.
- Push to `master` directly; there is no branch-protection / PR-flow expectation.
- Don't add `.env` files or example env files — the repo is expected to stay public, and any config sample risks leaking credentials patterns.

## What's intentionally NOT here

- No retries / backoff (MVP scope).
- No `--force` / forced resync flag.
- No schedule or cron trigger.
- No auth for GHCR / GCR / Quay.io sources — only Docker Hub is authenticated when configured.
