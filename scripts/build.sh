#!/usr/bin/env bash
#
# aliyun-ddns 本地构建脚本
# - 先跑本地单元测试与语法检查（可用 --no-test 跳过）
# - 用 docker buildx 构建单个平台的本地镜像并加载到本机 Docker
# - 不依赖 GitHub Actions，拉取最新代码后即可运行，用于快速验证/热修复
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
  BOLD=$'\033[1m'
  GREEN=$'\033[32m'
  YELLOW=$'\033[33m'
  RED=$'\033[31m'
  DIM=$'\033[2m'
  RESET=$'\033[0m'
else
  BOLD='' GREEN='' YELLOW='' RED='' DIM='' RESET=''
fi

info() { echo "${GREEN}==>${RESET} $*"; }
warn() { echo "${YELLOW}[提示]${RESET} $*"; }
die() { echo "${RED}[错误]${RESET} $*" >&2; exit 1; }

usage() {
  cat <<'EOF'
用法：
  ./scripts/build.sh [选项]

说明：
  本地构建 aliyun-ddns 镜像（默认 chengkni/aliyun-ddns:local），
  不覆盖 GHCR 上的已发布标签。构建前会运行 npm test 和语法检查。

选项：
  -t, --tag TAG             镜像名:标签（默认 chengkni/aliyun-ddns:local）
  -r, --registry URL        npm 包源（默认国内镜像 https://registry.npmmirror.com）
  -p, --platform PLATFORM   目标平台（默认当前宿主架构，如 linux/amd64）
      --no-test             跳过本地依赖安装、单元测试和语法检查
      --cache               启用 Docker 构建缓存（默认关闭，全量重建）
      --no-cache            显式关闭 Docker 构建缓存（默认行为）
  -y, --yes                 非交互模式，直接使用当前参数/默认值
  -n, --dry-run             只打印构建计划与命令，不执行
  -h, --help                显示本帮助

示例：
  ./scripts/build.sh
  ./scripts/build.sh --tag chengkni/aliyun-ddns:local --yes
  ./scripts/build.sh --dry-run
  ./scripts/build.sh --no-test --registry https://registry.npmjs.org
EOF
}

# ---------------------------------------------------------------- 参数解析
tag="${ALIYUN_DDNS_IMAGE:-chengkni/aliyun-ddns:local}"
registry="${NPM_REGISTRY:-https://registry.npmmirror.com}"
platform=""
use_cache=0
run_tests=1
assume_yes=0
dry_run=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    -t|--tag)
      [[ $# -ge 2 ]] || die "$1 需要一个值"
      tag="$2"; shift 2 ;;
    -r|--registry)
      [[ $# -ge 2 ]] || die "$1 需要一个值"
      registry="$2"; shift 2 ;;
    -p|--platform)
      [[ $# -ge 2 ]] || die "$1 需要一个值"
      platform="$2"; shift 2 ;;
    --no-test)
      run_tests=0; shift ;;
    --cache)
      use_cache=1; shift ;;
    --no-cache)
      use_cache=0; shift ;;
    -y|--yes)
      assume_yes=1; shift ;;
    -n|--dry-run)
      dry_run=1; shift ;;
    -h|--help)
      usage; exit 0 ;;
    *)
      echo "${RED}[错误]${RESET} 未知参数：$1" >&2
      usage >&2
      exit 2 ;;
  esac
done

case "$tag" in
  "ghcr.io/chengkni/aliyun-ddns:ddns-"*|"ghcr.io/chengkni/aliyun-ddns:latest"|"ghcr.io/chengkni/aliyun-ddns:sha-"*|"ghcr.io/chengkni/aliyun-ddns:build-"*)
    die "拒绝直接覆盖发布标签 $tag；请使用本地标签（如 chengkni/aliyun-ddns:local）" ;;
esac

default_arch="$(uname -m)"
case "$default_arch" in
  x86_64|amd64) default_arch="amd64" ;;
  aarch64|arm64) default_arch="arm64" ;;
  *) die "无法自动识别架构：$default_arch，请用 --platform 指定" ;;
esac
[[ -n "$platform" ]] || platform="linux/$default_arch"

git_rev="$(git -C "$ROOT_DIR" rev-parse --short HEAD 2>/dev/null || echo unknown)"
git_dirty=""
if ! git -C "$ROOT_DIR" diff --quiet 2>/dev/null || ! git -C "$ROOT_DIR" diff --cached --quiet 2>/dev/null; then
  git_dirty=" (dirty)"
fi

echo "${BOLD}构建计划${RESET}"
echo "  代码目录    : $ROOT_DIR"
echo "  源码提交    : ${git_rev}${git_dirty}"
echo "  镜像标签    : $tag"
echo "  目标平台    : $platform"
echo "  npm 源      : $registry"
echo "  构建前测试  : $([[ $run_tests -eq 1 ]] && echo '是（npm ci + test + node --check）' || echo '否')"
echo "  Docker 缓存 : $([[ $use_cache -eq 1 ]] && echo '启用' || echo '禁用')"
echo

if [[ -t 0 && $assume_yes -eq 0 && $dry_run -eq 0 ]]; then
  read -r -p "确认按以上计划开始构建？[y/N] " answer
  case "$answer" in
    y|Y|yes|YES) ;;
    *) echo "已取消"; exit 0 ;;
  esac
fi

# ---------------------------------------------------------------- 预检与测试
if [[ $run_tests -eq 1 ]]; then
  command -v node >/dev/null 2>&1 || die "未找到 node（需要 Node.js >= 20）"
  command -v npm >/dev/null 2>&1 || die "未找到 npm"
  node_major="$(node -p 'process.versions.node.split(".")[0]' 2>/dev/null || echo 0)"
  [[ "$node_major" -ge 20 ]] || die "Node.js 版本过低（当前 $(node --version)，需要 >= 20）"
fi

if [[ $dry_run -eq 0 ]]; then
  command -v docker >/dev/null 2>&1 || die "未找到 docker 命令"
  docker info >/dev/null 2>&1 || die "Docker daemon 不可用：请确认 Docker 已启动且当前用户有权限"
  if ! docker buildx version >/dev/null 2>&1; then
    die "未找到可用的 docker buildx。Debian/Ubuntu 可执行 sudo apt-get install -y docker-buildx-plugin"
  fi
fi

if [[ $run_tests -eq 1 && $dry_run -eq 0 ]]; then
  info "安装依赖并运行单元测试"
  (
    cd "$ROOT_DIR"
    npm ci --ignore-scripts --no-audit --no-fund --registry "$registry"
    npm test
    node --check src/index.js
    node --check src/lib.js
  )
  info "本地测试通过"
  echo
fi

# ---------------------------------------------------------------- 组装命令
build_cmd=(
  docker buildx build --load
  --platform "$platform"
  --tag "$tag"
  --build-arg "NPM_REGISTRY=$registry"
  --label "org.opencontainers.image.revision=$git_rev"
  --label "org.opencontainers.image.title=aliyun-ddns"
)
if [[ $use_cache -eq 0 ]]; then
  build_cmd+=(--no-cache)
fi
build_cmd+=("$ROOT_DIR")

print_cmd() {
  local out=() arg
  for arg in "$@"; do
    if [[ "$arg" =~ ^[A-Za-z0-9_./:=+-]+$ ]]; then
      out+=("$arg")
    else
      out+=("$(printf '%q' "$arg")")
    fi
  done
  printf '%s\n' "${out[*]}"
}

if [[ $dry_run -eq 1 ]]; then
  echo "${DIM}执行命令：${RESET}"
  print_cmd "${build_cmd[@]}"
  exit 0
fi

echo
info "开始构建镜像 $tag ..."
"${build_cmd[@]}"

size_bytes="$(docker image inspect "$tag" --format '{{.Size}}' 2>/dev/null || true)"
if [[ "$size_bytes" =~ ^[0-9]+$ ]]; then
  info "构建完成：$tag（约 $((size_bytes / 1024 / 1024)) MB）"
else
  info "构建完成：$tag"
fi
cat <<EOF

本地使用方式：
  在 deploy/.env 设置（或在命令前临时指定）：
    ALIYUN_DDNS_IMAGE=$tag
  然后：
    cd deploy && docker compose up -d --force-recreate

回滚到上游发布镜像：删除 deploy/.env 里的 ALIYUN_DDNS_IMAGE 或改回 ghcr.io/chengkni/aliyun-ddns 标签。
EOF
