#!/usr/bin/env bash
# 同步 images.txt 中启用的镜像。凭据由调用方通过 skopeo login 配置。
set -euo pipefail

registry="${REGISTRY:-registry.cn-beijing.aliyuncs.com}"
registry="${registry%/}"
manifest="$(dirname "$0")/images.txt"

usage() {
	echo '用法：bash sync.sh [validate [file] | plan | sync | help]'
	echo '默认执行同步。validate 离线校验，plan 离线列出源和目标。'
}

parse_manifest() {
	# 避免把短主机名当成 Docker Hub 路径。
	if [[ ! $registry =~ ^[a-zA-Z0-9.-]+(:[0-9]+)?$ || ( $registry != localhost && $registry != *[.:]* ) ]]; then
		echo 'REGISTRY 请填写仓库域名或主机名加端口，省略协议和路径' >&2
		return 1
	fi

	# 只检查清单结构和目标冲突，完整的镜像引用由 Skopeo 解析。
	LC_ALL=C awk -F'|' -v registry="$registry" '
	function fail(msg) {
		printf "第 %d 行：%s\n", NR, msg > "/dev/stderr"
		errors++
	}
	{
		sub(/#.*/, "")
		if (/^[[:space:]]*$/) next
		for (i = 1; i <= NF; i++) gsub(/^[[:space:]]+|[[:space:]]+$/, "", $i)
		if (NF != 2 || $1 !~ /^[a-z0-9][a-z0-9._-]*$/ || $2 !~ /^[a-zA-Z0-9][a-zA-Z0-9._:\/-]*$/) {
			fail("请按 命名空间|源镜像 填写，源镜像仅支持名称或标签"); next
		}

		name = $2
		sub(/.*\//, "", name)
		if (name == "" || name ~ /^:|:$/) { fail("镜像名或标签为空"); next }
		if (name !~ /:/) name = name ":latest"
		dest = registry "/" $1 "/" name
		if (dest in seen) { fail("目标重复 " dest "，首次出现于第 " seen[dest] " 行"); next }
		seen[dest] = NR
		if (!($1 in ns)) { ns[$1] = 1; namespaces++ }
		count++
		print $2 "|" dest
	}
	END {
		if (errors) exit 1
		if (!count) { print "清单没有启用任何镜像" > "/dev/stderr"; exit 1 }
		printf "校验通过：%d 个镜像，%d 个命名空间\n", count, namespaces > "/dev/stderr"
	}' "$1"
}

case "${1-sync}" in
	help|-h|--help) usage; exit 0 ;;
	validate)
		(( $# <= 2 )) || { usage >&2; exit 2; }
		parse_manifest "${2:-$manifest}" >/dev/null
		exit 0 ;;
	plan|sync) (( $# <= 1 )) || { usage >&2; exit 2; } ;;
	*) usage >&2; exit 2 ;;
esac

plan=$(parse_manifest "$manifest")
if [[ ${1:-} == plan ]]; then
	printf '%s\n' "${plan//|/ → }"
	exit 0
fi

for tool in skopeo jq; do
	command -v "$tool" >/dev/null || { echo "缺少 $tool" >&2; exit 1; }
done
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

inspect() {
	skopeo inspect --retry-times 2 --raw "docker://$1" > "$tmp/$2" || return 1
	skopeo manifest-digest "$tmp/$2"
}

sync_one() {
	local src="$1" dest="$2" digest current amd64
	status="源端读取失败"
	digest=$(inspect "$src" source) || return 1
	if ! current=$(inspect "$dest" target 2>"$tmp/error") &&
		! grep -Eqi '(manifest|name)[ _]unknown' "$tmp/error"; then
		cat "$tmp/error" >&2
		status="目标端读取失败"
		return 1
	fi
	if [[ $digest == "$current" ]]; then
		status="跳过（摘要一致）"
		return 0
	fi

	# 之前回退过的目标只包含 amd64 子清单。
	status="源清单解析失败"
	amd64=$(jq -r 'first(.manifests[]? | select(.platform.os == "linux" and .platform.architecture == "amd64") | .digest) // empty' "$tmp/source") || return 1
	if [[ -n $amd64 && $amd64 == "$current" ]]; then
		status="跳过（linux/amd64 一致）"
		return 0
	fi

	status="复制失败"
	if skopeo copy --retry-times 2 --all "docker://$src" "docker://$dest" 2>"$tmp/error"; then
		status="同步成功"
		return 0
	fi
	cat "$tmp/error" >&2
	# 仅对 ACR 不支持的 OCI 构建证明回退，其他错误直接报告失败。
	[[ -n $amd64 ]] || return 1
	grep -Fqi 'unknown manifest class for application/vnd.oci.empty.v1+json' "$tmp/error" || return 1
	skopeo --override-os linux --override-arch amd64 copy --retry-times 2 "docker://$src" "docker://$dest" || return 1
	status="同步成功（仅 linux/amd64）"
}

summary=${GITHUB_STEP_SUMMARY:-/dev/null}
printf '## 镜像同步结果\n\n| 结果 | 源镜像 | 目标镜像 |\n|---|---|---|\n' >> "$summary"
failed=0
while IFS='|' read -r source target; do
	echo "检查 $source → $target"
	if ! sync_one "$source" "$target"; then
		failed=$((failed + 1))
	fi
	echo "${status}：$source → $target"
	printf '| %s | %s | %s |\n' "$status" "$source" "$target" >> "$summary"
done <<< "$plan"
printf '\n同步失败数：%d\n' "$failed" | tee -a "$summary"
exit "$((failed > 0))"
