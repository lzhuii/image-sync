# Image Sync

[English](README.md) · **简体中文** · [同步清单](images.txt) · [工作流](.github/workflows/sync.yml)

用 GitHub Actions 或本地 Bash 将项目依赖的容器镜像同步到阿里云容器镜像服务（ACR）。Skopeo 直接在镜像仓库之间复制，无需启动 Docker 守护进程。

在 `images.txt` 中写一行：

```text
my-images|docker.io/library/postgres:18-alpine
```

同步完成后，部署机器就能从自己的仓库拉取。以下示例使用北京地域的默认地址，实际操作时请替换为你的实例地址和命名空间。

```bash
docker pull registry.cn-beijing.aliyuncs.com/my-images/postgres:18-alpine
```

**每次推送到 `master` 都会检查全部启用项**，包括只改文档的提交。摘要一致的镜像会跳过。同步只更新目标仓库，不会重启服务，也不会删除清单中已移除的镜像。

## 第一次同步

### 1. 准备目标仓库

在 [ACR 控制台](https://cr.console.aliyun.com/) 确认实例的公网地址，创建命名空间（示例为 `my-images`）。如果没有启用自动创建仓库，请先在该命名空间下创建 `postgres` 仓库。确认使用的账号有推送权限。

在 GitHub 上 Fork 本项目。先检查 [sync.sh](sync.sh) 和 [sync.yml](.github/workflows/sync.yml)，再在你自己的仓库中配置凭据。

### 2. 配置 GitHub Secrets

进入 **Settings → Secrets and variables → Actions → New repository secret**，分别添加以下密钥。

| 名称 | 必填 | 填写内容 |
|---|---|---|
| `ACR_USERNAME` | 是 | ACR 控制台「访问凭证」中的镜像仓库登录名 |
| `ACR_PASSWORD` | 是 | ACR 个人版的镜像仓库固定密码 |
| `DOCKERHUB_USERNAME` | 否 | Docker Hub 用户名，和下一项一起设置 |
| `DOCKERHUB_TOKEN` | 否 | 有拉取权限的 Docker Hub 访问令牌 |

> [!IMPORTANT]
> ACR 个人版请使用[镜像仓库登录凭据](https://help.aliyun.com/zh/acr/user-guide/use-a-container-registry-personal-edition-instance-to-push-and-pull-images)。不要填入阿里云账号的 AccessKey ID 或 AccessKey Secret。不要把密码、令牌写进清单或提交到 Git。

### 3. 设置地址和清单，一次提交

1. 打开 [sync.yml](.github/workflows/sync.yml)，将 `jobs.sync.env.REGISTRY` 改为实例的公网主机名，省略 `https://` 和命名空间。默认值为 `registry.cn-beijing.aliyuncs.com`。脚本与工作流登录步骤都会使用这个值。
2. 用上面的单行示例**替换** [images.txt](images.txt) 的内容，修改命名空间。仓库自带的其他启用项也会被同步，首次试跑建议只保留一行。
3. 在 Fork 的 **Actions** 页面按提示启用工作流。将两个文件一起提交到 `master`，避免用旧清单触发同步。

在本地克隆的 Fork 中，可以先离线预览，再推送：

```bash
REGISTRY=registry.cn-beijing.aliyuncs.com bash sync.sh plan
git add images.txt .github/workflows/sync.yml
git commit -m "配置项目镜像同步"
git push origin master
```

本地脚本不会读取工作流 YAML。若改过地址，请在预览命令中也替换 `REGISTRY`。使用完整域名、IPv4 地址或 `localhost`。其他单段主机名需带端口（如 `mirror:5000`），以免被当作 Docker Hub 路径。

### 4. 检查结果

在 **Actions → Sync Container Images to ACR** 打开本次运行，查看 **Summary**。以下是结果示例，实际摘要每个启用项占一行。

| 结果 | 源镜像 | 目标镜像 |
|---|---|---|
| 同步成功 | `docker.io/library/postgres:18-alpine` | `registry.cn-beijing.aliyuncs.com/my-images/postgres:18-alpine` |

在部署机器上登录目标仓库，拉取镜像验证结果。私有仓库需要有拉取权限的账号。

```bash
docker login registry.cn-beijing.aliyuncs.com
docker pull registry.cn-beijing.aliyuncs.com/my-images/postgres:18-alpine
```

若失败数大于零，脚本会返回非零退出码。其他已成功复制的镜像会保留。修复凭据或网络问题后，可在 Actions 中重新运行原任务。如果修改了清单，请推送新提交。

## 清单如何映射到目标地址

每行写 `命名空间|源镜像`。目标地址由 `REGISTRY`、命名空间、源地址最后一段组成。源端的组织名和父路径不会保留。

| 清单条目 | 目标路径（省略 REGISTRY） |
|---|---|
| <code>base&#124;alpine</code> | `base/alpine:latest` |
| <code>infra&#124;docker.gitea.com/gitea:28.5.0</code> | `infra/gitea:28.5.0` |
| <code>infra&#124;docker.io/gitea/runner:6.2.1</code> | `infra/runner:6.2.1` |

- 空行和 `#` 后的内容会被忽略。分隔符两边允许空白，每个有效行只能有一个 `|`。
- 至少启用一项，两个字段都要填写。源地址可以带端口和标签，如 `mirror.example.com:5000/team/app:RC1`。暂不接受 `@sha256:…` 引用。
- 目标不能重复。例如 `base|alpine` 和 `base|docker.io/library/alpine:latest` 会写入同一标签。保留其中一项，或改用不同命名空间。
- `18-alpine` 等浮动标签只在下一次运行时检查更新。当前工作流没有定时任务或手动触发入口。

## 本地运行

在仓库根目录执行。离线命令使用 Bash、awk 和常见 Unix 工具，无需登录仓库。

| 命令 | 行为 |
|---|---|
| `bash sync.sh validate` | 离线检查默认清单，出错时报告行号，通过时显示镜像数和命名空间数 |
| `bash sync.sh validate other.txt` | 仅检查指定文件，不改变默认同步清单 |
| `bash sync.sh plan` | 离线列出默认清单的源地址和目标地址 |
| `bash sync.sh` 或 `bash sync.sh sync` | 校验默认清单，联网检查并复制镜像 |
| `bash sync.sh help` | 显示帮助 |

离线检查只核对清单的基本格式和目标冲突。同步时，Skopeo 逐项解析完整镜像地址并访问仓库。地址或标签有误时，该项会失败，其余项继续。实际同步需要 Skopeo 和 jq。以下示例适用于 Debian / Ubuntu：

```bash
sudo apt-get update
sudo apt-get install -y skopeo jq
export REGISTRY=registry.cn-beijing.aliyuncs.com
bash sync.sh plan
skopeo login "$REGISTRY"
# 按需登录源仓库
# skopeo login docker.io
bash sync.sh
```

本地可以用 `GITHUB_STEP_SUMMARY=summary.md bash sync.sh` 将报告追加到文件。**这条命令会实际同步镜像。**

## 同步策略与故障排查

脚本先校验整份清单，再按顺序检查镜像。工作流还会在登录前执行 ShellCheck 和清单校验。Skopeo 对可重试的检查和复制错误最多重试两次。

- **跳过（摘要一致）**：源和目标的顶层清单摘要相同。
- **跳过（linux/amd64 一致）**：目标摘要与源索引中的 Linux amd64 子清单一致。这不保证目标包含其他平台。
- **同步成功（仅 linux/amd64）**：脚本先用 `--all` 复制全部平台。仅当复制报错包含 `unknown manifest class for application/vnd.oci.empty.v1+json` 且源包含 Linux amd64 时，才回退到单架构复制。ARM64 部署请先检查目标架构。
- **同一标签反复复制**：镜像仓库或 Skopeo 转换清单格式后，摘要可能不同。可用 `skopeo inspect --raw docker://完整镜像地址` 对比两端清单。

| 现象 | 建议检查 |
|---|---|
| 推送后没有运行记录 | 确认推送到了 Fork 的 `master` 分支，并已启用 Actions |
| `401` / `403` | 确认报错来自源端还是目标端。核对登录地址、凭据和仓库权限 |
| Docker Hub 返回 `429` | 检查[使用限制](https://docs.docker.com/docker-hub/usage/)，配置成对的 Docker Hub 密钥 |
| 源端读取失败 | 核对镜像路径、标签和可见性。工作流仅为 Docker Hub 提供可选的源端登录 |
| 目标端读取失败 | 只有明确报告清单或仓库不存在时才尝试首次复制。单独的 `404` 也可能来自认证服务，请核对访问地址 |
| 目标仓库不存在或推送被拒绝 | 核对命名空间、自动建仓设置、写权限和实例配额 |

公开仓库中的清单、日志和摘要可能暴露镜像名称及仓库地址。使用前请查看 [GitHub Actions 使用条款](https://docs.github.com/en/site-policy/github-terms/github-terms-for-additional-products-and-features)与[计费说明](https://docs.github.com/en/billing/concepts/product-billing/github-actions)，并遵守源镜像的分发许可。

## 许可证

[MIT](LICENSE)
