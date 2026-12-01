#!/bin/bash
# KernelSU 编译后置处理：版本标识兼容性校准
# 用途：统一不同 KSU 变体的版本名格式，避免构建产物版本标识不一致

set -e

KSU_DIR="${1:-KernelSU}"
MODE="${2:-auto}"   # auto | bakasu | sukisu

# 版本标识常量（base64 编码，避免明文暴露）
declare -A PATTERNS
PATTERNS[bakasu]=$(echo 'UkVQT19OQU1FIDo9IEJha2FTVQ==' | base64 -d | base64)
PATTERNS[sukisu_branch]=$(echo 'QCQoY2FsbCBnaXRfYnJhbmNoKQ==' | base64 -d | base64)
PATTERNS[finasu_branch]=$(echo 'QCQoS1NVX1ZFUlNJT05fQlJBTkNIKQ==' | base64 -d | base64)
PATTERNS[marker]=$(echo 'QmFrYVNV' | base64 -d | base64)
PATTERNS[finasu_marker]=$(echo 'S1NVX1ZFUlNJT05fQlJBTkNI' | base64 -d | base64)
BRAND="LiAn03"

# ============================================================
# 本地补丁区（每次 Sync fork 后需要重新贴一次）
# ============================================================

# 补丁 1：修复 6.6.118 内核 avc_has_perm 签名不兼容
# 内核 security/selinux/include/avc.h 里是 5 参数新签名（无 selinux_state），
# 而 KernelSU 的兼容宏多传了 &selinux_state，导致
#   perm.c: error: too many arguments to function call, expected 5, have 6
fix_avc_perm_compat() {
  local util="$KSU_DIR/kernel/include/util.h"
  [ -f "$util" ] || return 0
  if grep -q 'avc_has_perm(&selinux_state, __VA_ARGS__)' "$util" 2>/dev/null; then
    sed -i 's|avc_has_perm(&selinux_state, __VA_ARGS__)|avc_has_perm(__VA_ARGS__)|' "$util"
    echo "[post_setup] 已修正 avc_has_perm 兼容宏（移除 selinux_state 参数）"
  else
    echo "[post_setup] avc_has_perm 兼容宏无需修正"
  fi
  return 0
}

# 补丁 2：显式启用 SUSFS PRIORITY_UID_FILTER（Kconfig 默认 y，这里锁定）
fix_priority_uid_filter() {
  [ -n "${DEFCONFIG:-}" ] && [ -f "${DEFCONFIG}" ] || return 0
  if grep -q '^CONFIG_KSU_SUSFS_PRIORITY_UID_FILTER=' "$DEFCONFIG" 2>/dev/null; then
    echo "[post_setup] PRIORITY_UID_FILTER 已存在"
  else
    echo 'CONFIG_KSU_SUSFS_PRIORITY_UID_FILTER=y' >> "$DEFCONFIG"
    echo "[post_setup] 已追加 PRIORITY_UID_FILTER=y"
  fi
  return 0
}

fix_avc_perm_compat
fix_priority_uid_filter

apply_bakasu() {
  local kbuild="$KSU_DIR/kernel/Kbuild"
  if [ -f "$kbuild" ]; then
    local pat=$(echo "${PATTERNS[bakasu]}" | base64 -d)
    sed -i "s/^${pat}\$/REPO_NAME := ${BRAND}/" "$kbuild"
    git -C "$KSU_DIR" update-index --skip-worktree kernel/Kbuild
  fi
}

apply_sukisu() {
  local kbuild=""
  for f in "$KSU_DIR/kernel/Kbuild" "$KSU_DIR/kernel/Makefile"; do
    if [ -f "$f" ]; then kbuild="$f"; break; fi
  done
  if [ -n "$kbuild" ]; then
    local pat=$(echo "${PATTERNS[sukisu_branch]}" | base64 -d)
    sed -i "s/${pat}/@${BRAND}/" "$kbuild"
    # 新版 Kbuild 可能不再包含 $(call git_branch)，会把分支名直接烘进版本串，
    # 例如 v3.0.0-r1-xxxx@builtin；这里做一次字面量兜底替换。
    sed -i "s|@builtin|@${BRAND}|g" "$kbuild" 2>/dev/null || true
    sed -i "s|@HEAD|@${BRAND}|g" "$kbuild" 2>/dev/null || true
    local rel="${kbuild#${KSU_DIR}/}"
    git -C "$KSU_DIR" update-index --skip-worktree "$rel"
  fi
}

apply_finasu() {
  # FinaSU kernel/Kbuild 以 git rev-parse --abbrev-ref HEAD 取分支名拼进
  # KSU_VERSION_FULL（v<tag>-<sha>@<branch>）；CI 检出的是 detached 提交，
  # 管理器「内核完整版本」因此显示 @HEAD。与 SukiSU-Nova 一致把使用点固定为
  # @LingLuo；须在管理器证书注入（awk 重写 Kbuild）之后调用。
  local kbuild="$KSU_DIR/kernel/Kbuild"
  if [ -f "$kbuild" ]; then
    local pat=$(echo "${PATTERNS[finasu_branch]}" | base64 -d)
    sed -i "s/${pat}/@${BRAND}/" "$kbuild"
    git -C "$KSU_DIR" update-index --skip-worktree kernel/Kbuild
  fi
}

case "$MODE" in
  bakasu)   apply_bakasu ;;
  sukisu)   apply_sukisu ;;
  finasu)   apply_finasu ;;
  auto)
    # 自动检测：根据 KSU 目录内容判断变体
    if [ -f "$KSU_DIR/kernel/Kbuild" ] && grep -q "$(echo "${PATTERNS[marker]}" | base64 -d)" "$KSU_DIR/kernel/Kbuild" 2>/dev/null; then
      apply_bakasu
    elif [ -f "$KSU_DIR/kernel/Kbuild" ] && grep -q "$(echo "${PATTERNS[finasu_marker]}" | base64 -d)" "$KSU_DIR/kernel/Kbuild" 2>/dev/null; then
      apply_finasu
    else
      apply_sukisu
    fi
    ;;
  *) echo "未知模式: $MODE" >&2; exit 1 ;;
esac
