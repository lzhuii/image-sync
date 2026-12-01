#!/usr/bin/env bash
# 同步 images.txt 中的镜像到目标仓库
# 用法：
#   bash sync.sh            执行同步
#   bash sync.sh validate   仅校验 images.txt，不联网
set -euo pipefail

REGISTRY="${REGISTRY:-registry.cn-beijing.aliyuncs.com}"
REGISTRY="${REGISTRY%/}"

usage() {
	cat <<EOF
用法：bash sync.sh [validate]

参数：
  validate  仅校验 images.txt 格式，不联网、不同步

环境变量：
  REGISTRY        目标仓库地址（默认 ${REGISTRY}）

源端凭据通过 skopeo 默认 authfile 读取，由调用方（如 GitHub Actions）
预先执行 skopeo login 完成。本脚本不处理认证。
EOF
}

# 解析 images.txt，输出 "namespace|source_image" 格式
# 跳过空行、注释、字段不足的行；去除首尾空白和行内注释
parse_images() {
	local input="${1:-images.txt}"
	awk -F'|' '
        /^[[:space:]]*#/ { next }
        /^[[:space:]]*$/ { next }
        {
            sub(/[[:space:]]*#.*/, "")
            if (NF < 2) next
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", $1)
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2)
            if ($1 != "" && $2 != "") print $1 "|" $2
        }
    ' "$input"
}

validate_manifest() {
	local input="${1:-images.txt}"

	awk -F'|' '
        BEGIN { errors = 0; count = 0 }
        /^[[:space:]]*#/ { next }
        /^[[:space:]]*$/ { next }
        {
            sub(/[[:space:]]*#.*/, "")
            if (NF < 2) {
                printf "错误：行 %d 缺少 \"|\" 分隔符\n", NR > "/dev/stderr"
                errors++
                next
            }
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", $1)
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2)
            if ($1 == "") {
                printf "错误：行 %d 命名空间为空\n", NR > "/dev/stderr"
                errors++
                next
            }
            if ($2 == "") {
                printf "错误：行 %d 源镜像为空\n", NR > "/dev/stderr"
                errors++
                next
            }
            key = $1 "|" $2
            if (key in seen) {
                printf "错误：行 %d 重复条目 %s\n", NR, key > "/dev/stderr"
                errors++
            } else {
                seen[key] = 1
                namespaces[$1] = 1
                count++
                # 目标名取源镜像 basename，同命名空间下不同源可能撞名
                name = $2
                sub(/.*\//, "", name)
                destkey = $1 "/" name
                if (destkey in destseen) {
                    printf "错误：行 %d 目标冲突：%s 与 %s 都映射到 %s\n", NR, destseen[destkey], $2, destkey > "/dev/stderr"
                    errors++
                } else {
                    destseen[destkey] = $2
                }
            }
        }
        END {
            ns_count = 0
            for (ns in namespaces) ns_count++
            if (errors > 0) {
                printf "校验失败：%d 个错误\n", errors > "/dev/stderr"
                exit 1
            }
            printf "校验通过：%d 条镜像，%d 个命名空间\n", count, ns_count > "/dev/stderr"
        }
    ' "$input"
}

# 将一行结果写入 GitHub Actions 摘要（仅在设置了 GITHUB_STEP_SUMMARY 时生效）
summary_row() {
	[ -n "${GITHUB_STEP_SUMMARY:-}" ] || return 0
	# 单引号内的反引号是 Markdown 代码标记，不是命令替换
	# shellcheck disable=SC2016
	printf '| %s | `%s` | `%s` |\n' "$1" "$2" "$3" >>"$GITHUB_STEP_SUMMARY"
}

sync_one() {
	local namespace="$1" source="$2"
	local dest="${REGISTRY}/${namespace}/${source##*/}"
	local src_digest dest_digest amd64_digest

	src_digest=$(skopeo inspect --format '{{.Digest}}' "docker://$source") || {
		echo "✗ 失败 $source → ${dest}（源端拉取失败）"
		summary_row "✗ 源端拉取失败" "$source" "$dest"
		return 1
	}

	# 目标可能不存在（首次同步），失败不算错
	dest_digest=$(skopeo inspect --format '{{.Digest}}' "docker://$dest" 2>/dev/null) || true
	if [ -n "$dest_digest" ]; then
		if [ "$src_digest" = "$dest_digest" ]; then
			echo "○ 跳过 $source → ${dest}（digest 一致 ${src_digest:0:19}...）"
			summary_row "○ 跳过" "$source" "$dest"
			return 0
		fi
		# 目标可能是 amd64 回退产生的单架构镜像：与源 manifest list 的
		# amd64 子 manifest digest 比对，一致则同样跳过，避免每次重推
		amd64_digest=$(skopeo inspect --override-arch amd64 --override-os linux --format '{{.Digest}}' "docker://$source" 2>/dev/null) || true
		if [ -n "$amd64_digest" ] && [ "$amd64_digest" = "$dest_digest" ]; then
			echo "○ 跳过 $source → ${dest}（amd64 digest 一致 ${amd64_digest:0:19}...）"
			summary_row "○ 跳过（amd64）" "$source" "$dest"
			return 0
		fi
	fi

	if skopeo copy -a "docker://$source" "docker://$dest"; then
		echo "✓ 同步 $source → ${dest}（多架构）"
		summary_row "✓ 多架构" "$source" "$dest"
		return 0
	fi

	echo "！ 多架构失败，回退到 --override-arch amd64"
	if ! skopeo copy --override-arch amd64 --override-os linux "docker://$source" "docker://$dest"; then
		echo "✗ 失败 $source → ${dest}（复制失败）"
		summary_row "✗ 复制失败" "$source" "$dest"
		return 1
	fi
	echo "✓ 同步 $source → ${dest}（单架构 amd64）"
	summary_row "✓ 单架构 amd64" "$source" "$dest"
}

main() {
	local failures=0 namespace source

	if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
		{
			echo "## 镜像同步结果"
			echo ""
			echo "| 结果 | 源镜像 | 目标镜像 |"
			echo "|---|---|---|"
		} >>"$GITHUB_STEP_SUMMARY"
	fi

	while IFS='|' read -r namespace source; do
		sync_one "$namespace" "$source" || failures=$((failures + 1))
	done < <(parse_images images.txt)

	if [ "$failures" -gt 0 ]; then
		echo "" >&2
		echo "汇总：失败 $failures 个镜像" >&2
		if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
			printf '\n**失败 %d 个镜像**\n' "$failures" >>"$GITHUB_STEP_SUMMARY"
		fi
		exit 1
	fi

	if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
		printf '\n全部条目处理完成，无失败。\n' >>"$GITHUB_STEP_SUMMARY"
	fi
}

case "${1:-}" in
validate) validate_manifest "${2:-images.txt}" ;;
help | -h | --help) usage ;;
"") main ;;
*)
	echo "未知参数：$1" >&2
	usage
	exit 2
	;;
esac
