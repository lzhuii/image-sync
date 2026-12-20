# image-sync 维护指南

本仓库用 [sync.sh](sync.sh) 将 [images.txt](images.txt) 中启用的镜像同步到阿里云 ACR。可在本地执行，也可通过 [GitHub Actions](.github/workflows/sync.yml) 执行。用户操作步骤见 [中文 README](README.zh.md)。行为变更时同步更新 [英文 README](README.md) 和中文 README。

## 修改与验证

- 在仓库根目录操作。保留单个 Bash 脚本和单次 awk 解析，不引入包管理器、测试框架、CI 矩阵或其他工具链。
- 离线命令只需 Bash、awk 和常用 Unix 工具。修改脚本后检查语法、清单与目标映射，有 ShellCheck 时在推送前运行。
- 兼容 macOS Bash 3.2。变量后紧接中文或全角标点时使用花括号，例如 `${dest}（`，避免 `set -u` 下变量名解析错误。
- 提交信息和清单注释用中文。沿用直接推送到 `master` 的流程，每次推送都会触发实际同步。

```bash
bash -n sync.sh
bash sync.sh validate
bash sync.sh plan
shellcheck -x sync.sh
```

## 清单与映射

- 保留 `cn-base`、`cn-infra`、`lzhui` 等分组标题。注释或取消注释对应行来停用或启用镜像。停用不会删除目标仓库已有的镜像。
- 每行写 `命名空间|源镜像`。先去掉 `#` 起的注释，忽略空行，再校验分隔符和两侧字段。清单至少启用一项。
- `validate [file]`、`plan` 和 `sync` 共用解析器。仅 `validate` 可指定其他文件。离线检查清单基本格式和目标冲突，报告镜像数和命名空间数。完整镜像引用由 Skopeo 在同步时解析。
- 目标为 `REGISTRY/命名空间/镜像名:标签`。移除源地址的仓库主机和父路径，省略标签时补 `:latest`。校验按完整目标地址检测冲突，保留同名镜像的不同标签。整份清单通过后才开始同步。
- 修改解析器时至少验证带端口的源地址、行尾注释和默认标签冲突。下例第二条应返回 1 并报告两行的位置。

```bash
printf '%s\n' 'infra | mirror.example.com:5000/team/app:RC1 # 示例' | bash sync.sh validate -
printf '%s\n' 'base|alpine' 'base|docker.io/library/alpine:latest' | bash sync.sh validate -
```

## 同步与工作流

- 工作流只监听 `master` 推送，不添加定时或手动触发。保留并发组 `sync-images`，不取消正在运行的同步。ShellCheck 和清单校验在登录前执行。
- `REGISTRY` 默认使用北京公网地址 `registry.cn-beijing.aliyuncs.com`。本地预览和同步需自行传入改过的地址。工作流的登录步骤和脚本使用同一个值。
- ACR 登录使用 `ACR_USERNAME` 和 `ACR_PASSWORD`。仅在 `DOCKERHUB_USERNAME` 和 `DOCKERHUB_TOKEN` 同时存在时登录 Docker Hub。其他源默认匿名访问。不要添加 `.env` 或示例凭据文件。
- 实际同步需要 Skopeo 和 jq。本地先执行 `skopeo login "$REGISTRY"`（先设置该变量），再运行 `bash sync.sh` 或 `bash sync.sh sync`。检查和复制使用 `--retry-times 2`，不额外实现重试或强制同步。
- 对 `inspect --raw` 的原始清单使用 `manifest-digest`。先比较两端顶层摘要，再用 jq 从源索引提取 Linux amd64 子清单摘要与目标比较。格式转换可能导致反复复制。
- 目标返回 `MANIFEST_UNKNOWN` 或 `NAME_UNKNOWN` 时按首次同步处理，单独的 HTTP 404 不足以确定目标缺失。优先 `copy --all`，只有源含 Linux amd64 且遇到指定的 OCI 构建证明兼容错误才回退到该平台。
- 逐项串行处理，单项失败后继续。设置 `GITHUB_STEP_SUMMARY` 时追加逐项结果表和失败数。任一镜像失败时最终退出码为 1，未知命令返回 2。
