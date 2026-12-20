# Image Sync

**English** · [简体中文](README.zh.md) · [Image list](images.txt) · [Workflow](.github/workflows/sync.yml)

Mirror your project's container images to Alibaba Cloud Container Registry (ACR) with GitHub Actions or a local Bash script. Skopeo copies images between registries without a Docker daemon.

Add one line to `images.txt`:

```text
my-images|docker.io/library/postgres:18-alpine
```

After the sync, pull the image from your own registry on the deployment host. The examples use the default Beijing endpoint. Substitute your instance's hostname and namespace throughout.

```bash
docker pull registry.cn-beijing.aliyuncs.com/my-images/postgres:18-alpine
```

**Every push to `master` checks all active entries**, including pushes that only change documentation. Matching digests skip the copy. Syncing updates the destination registry. It never restarts services or deletes images removed from the list.

## Run your first sync

### 1. Prepare the destination

In the [ACR console](https://cr.console.aliyun.com/), find your instance's public endpoint and create a namespace such as `my-images`. If automatic repository creation is disabled, create the `postgres` repository in that namespace first. Check that your account can push to it.

Fork this project on GitHub. Review [sync.sh](sync.sh) and [sync.yml](.github/workflows/sync.yml) before configuring credentials in your fork.

### 2. Add GitHub secrets

Go to **Settings → Secrets and variables → Actions → New repository secret**. Add each secret separately.

| Name | Required | Value |
|---|---|---|
| `ACR_USERNAME` | Yes | Registry login name shown under **Access Credentials** in ACR |
| `ACR_PASSWORD` | Yes | Fixed registry password for ACR Personal Edition |
| `DOCKERHUB_USERNAME` | No | Docker Hub username, set together with the token below |
| `DOCKERHUB_TOKEN` | No | Docker Hub access token with pull permission |

> [!IMPORTANT]
> For ACR Personal Edition, use the [registry login credentials](https://help.aliyun.com/zh/acr/user-guide/use-a-container-registry-personal-edition-instance-to-push-and-pull-images). Do not enter your Alibaba Cloud AccessKey ID or AccessKey Secret. Keep passwords and tokens out of the image list and Git history.

### 3. Commit the endpoint and image list together

1. In [sync.yml](.github/workflows/sync.yml), set `jobs.sync.env.REGISTRY` to your instance's public hostname without `https://` or a namespace. The default is `registry.cn-beijing.aliyuncs.com`. Both the workflow login and the sync script use this value.
2. **Replace** the contents of [images.txt](images.txt) with the single example above and change the namespace. Any other active lines shipped with the fork will also be synced.
3. Enable workflows on the **Actions** tab of your fork if prompted. Commit both files together to `master` to avoid running against the old list.

From a local clone of your fork, preview the mapping offline before pushing:

```bash
REGISTRY=registry.cn-beijing.aliyuncs.com bash sync.sh plan
git add images.txt .github/workflows/sync.yml
git commit -m "Configure project image sync"
git push origin master
```

The local script does not read the workflow YAML. If you changed the endpoint, also change `REGISTRY` in the preview command. Use a fully qualified domain name, an IPv4 address or `localhost`. Other single-label hosts need a port (e.g. `mirror:5000`) to avoid being interpreted as Docker Hub paths.

### 4. Verify the result

Go to **Actions → Sync Container Images to ACR**, open the run and check **Summary**. The report uses Chinese status labels and shows one row per active entry. Here is an example.

| Result | Source | Destination |
|---|---|---|
| 同步成功 | `docker.io/library/postgres:18-alpine` | `registry.cn-beijing.aliyuncs.com/my-images/postgres:18-alpine` |

On the deployment host, log in to the destination registry and pull the image. For private repositories, use an account with pull permission.

```bash
docker login registry.cn-beijing.aliyuncs.com
docker pull registry.cn-beijing.aliyuncs.com/my-images/postgres:18-alpine
```

If any image fails, the script finishes the remaining entries and exits with a nonzero status. Successful copies stay in the registry. After fixing credentials or connectivity, rerun the job in Actions. If you edited the list, push a new commit.

## How image names map to destinations

Write one `namespace|source` entry per line. The destination combines `REGISTRY`, the namespace and the last component of the source reference. The source organization and parent directories are dropped.

| Entry | Destination path without REGISTRY |
|---|---|
| <code>base&#124;alpine</code> | `base/alpine:latest` |
| <code>infra&#124;docker.gitea.com/gitea:28.5.0</code> | `infra/gitea:28.5.0` |
| <code>infra&#124;docker.io/gitea/runner:6.2.1</code> | `infra/runner:6.2.1` |

- Blank lines and text after `#` are ignored. Each active line must contain exactly one `|`. Spaces around it are optional.
- Enable at least one entry. Both fields are required. Sources may include a port and a tag, as in `mirror.example.com:5000/team/app:RC1`. The parser does not accept `@sha256:…` references.
- Each destination must be unique. For example, `base|alpine` and `base|docker.io/library/alpine:latest` resolve to the same tag. Keep one entry or use different namespaces.
- Floating tags such as `18-alpine` are checked on the next run. The current workflow has no schedule or manual dispatch trigger.

## Run locally

Run these commands from the repository root. Offline commands use Bash, awk and standard Unix utilities. They require no registry login.

| Command | Behavior |
|---|---|
| `bash sync.sh validate` | Check the default list offline. Report line errors or image and namespace counts |
| `bash sync.sh validate other.txt` | Check another file without changing the default sync list |
| `bash sync.sh plan` | List source and destination references offline for the default list |
| `bash sync.sh` or `bash sync.sh sync` | Validate the default list, contact the registries and copy images |
| `bash sync.sh help` | Show usage |

Offline checks cover the basic list format and destination conflicts. During sync, Skopeo parses each full image reference and contacts the registries. An invalid reference or missing source tag fails that entry and the script continues with the others. A live sync requires Skopeo and jq. On Debian or Ubuntu:

```bash
sudo apt-get update
sudo apt-get install -y skopeo jq
export REGISTRY=registry.cn-beijing.aliyuncs.com
bash sync.sh plan
skopeo login "$REGISTRY"
# Optional source login
# skopeo login docker.io
bash sync.sh
```

To append the report to a local file, run `GITHUB_STEP_SUMMARY=summary.md bash sync.sh`. **This performs a live sync.**

## Sync behavior and troubleshooting

The script validates the entire list before checking images in order. The workflow also runs ShellCheck and validation before logging in. Skopeo retries transient inspect and copy failures up to twice.

- **跳过（摘要一致）** — The top-level manifest digests match.
- **跳过（linux/amd64 一致）** — The destination digest matches the Linux amd64 child manifest in the source index. Other platforms may be missing at the destination.
- **同步成功（仅 linux/amd64）** — Skopeo first tries to copy all platforms with `--all`. It falls back to Linux amd64 only if the copy error contains `unknown manifest class for application/vnd.oci.empty.v1+json` and the source contains Linux amd64. Check the destination platforms before deploying on ARM64.
- **Repeated copies of the same tag** — Registry or Skopeo format conversions can change manifest digests. Compare the manifests using `skopeo inspect --raw docker://FULL_IMAGE_REFERENCE` on each side.

| Symptom | What to check |
|---|---|
| No run after a push | Check that you pushed to `master` in your fork and enabled Actions |
| `401` / `403` | Identify which registry refused the request. Check the endpoint, credentials and repository permissions |
| Docker Hub returns `429` | Check [usage limits](https://docs.docker.com/docker-hub/usage/) and set both Docker Hub secrets |
| 源端读取失败 (source read failed) | Check the image path, tag and visibility. The workflow only provides optional source login for Docker Hub |
| 目标端读取失败 (destination read failed) | The script attempts a first copy only when the registry reports a missing manifest or repository. A generic `404` may come from the authentication service. Check the endpoint |
| Destination missing or push denied | Check the namespace, automatic repository creation, write permission and instance quotas |

Public image lists, logs and summaries can expose image names and registry addresses. Review [GitHub Actions terms](https://docs.github.com/en/site-policy/github-terms/github-terms-for-additional-products-and-features) and [billing](https://docs.github.com/en/billing/concepts/product-billing/github-actions). Check that the source image license allows redistribution.

## License

[MIT](LICENSE)
