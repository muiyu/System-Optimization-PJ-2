#!/usr/bin/env bash
# =====================================================================
# scripts/setup_deps.sh —— 准备 Python 依赖（必需）与 valgrind（可选），只装在项目目录内
#
# 由 run.sh 通过 `source` 调用。
#
# - uv（必需）：Python 依赖一律由 uv 在项目内虚拟环境 .venv/ 安装并固定版本
#   （matplotlib==3.10.9；使用系统 python3，不下载解释器；uv 缓存放在 .uv-cache/）。
#   没有 uv 时报错退出，不回退到系统 matplotlib。
# - valgrind（可选，用于缓存模拟）：系统已有就直接用；否则
#     apt 系统（Debian/Ubuntu）：apt-get download + dpkg -x 解包到项目内 .deps/（不需要 root）
#     dnf 系统（Oracle Linux / RHEL / Fedora 等）：dnf download + rpm2cpio | cpio（或 bsdtar）
#       解包到项目内 .deps/（不需要 root；dnf 缓存、日志也放在 .deps/dnf-cache/、.deps/dnf-log/；
#       跳过不可用的无关仓库；dnf4 在 /var/tmp 留下的本次新建的空锁目录会在结束后删除）
#     以上都做不到时（或其他系统）：只提示安装命令，跳过缓存分析
#   解包后通过 PATH / VALGRIND_LIB 只在本次运行中生效
#
# 不写系统目录，不写 ~/.local、~/.cache、~/.config，不改 shell 配置。
# run.sh 还把 TMPDIR、XDG_CACHE_HOME、XDG_STATE_HOME、XDG_DATA_HOME 指向项目内 .tmp/、.xdg/。
# 删除项目目录（或 .venv/ .uv-cache/ .deps/ .mplconfig/ .tmp/ .xdg/）即可完全清理。
#
# 环境变量：
#   LOCAL_DEPS=0   不在 .deps/ 中自动准备 valgrind（只用系统已有的）
# 注：dnf 分支已在 Oracle Linux 10.3（aarch64）上实测。
# =====================================================================

_sd_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOCAL_DEPS=${LOCAL_DEPS:-1}
UV_VERSION_TESTED=0.12.15   # 已测试的 uv 版本
MPL_VERSION=3.10.9          # 固定版本，保证各处出图一致

# ---- uv（必需）+ matplotlib ----
if ! command -v uv >/dev/null 2>&1; then
  echo "缺少必需工具: uv（用于在项目内 .venv/ 安装固定版本的 Python 依赖）"
  echo "  安装（已测试版本 $UV_VERSION_TESTED，x86_64 / aarch64 通用，装到 ~/.local/bin）："
  echo "    curl -LsSf https://astral.sh/uv/$UV_VERSION_TESTED/install.sh | sh"
  echo "  或：pipx install uv==$UV_VERSION_TESTED"
  exit 1
fi
_sd_venv="$_sd_root/.venv"
export UV_CACHE_DIR="$_sd_root/.uv-cache" UV_PYTHON_DOWNLOADS=never
export MPLCONFIGDIR="$_sd_root/.mplconfig"     # matplotlib 字体缓存放在项目内，不写 ~/.cache、~/.config
mkdir -p "$MPLCONFIGDIR"
if ! "$_sd_venv/bin/python" -c "import matplotlib, sys; sys.exit(matplotlib.__version__ != '$MPL_VERSION')" >/dev/null 2>&1; then
  echo "  - 用 uv 在项目内 .venv/ 安装 matplotlib==$MPL_VERSION"
  if ! { [ -x "$_sd_venv/bin/python" ] || uv venv -q --python "$(command -v python3)" "$_sd_venv"; } \
     || ! uv pip install -q --python "$_sd_venv/bin/python" "matplotlib==$MPL_VERSION"; then
    echo "uv 安装 matplotlib==$MPL_VERSION 失败（检查网络或 PyPI 访问），退出"
    exit 1
  fi
fi
export PATH="$_sd_venv/bin:$PATH"              # 之后的 python3 指向项目内虚拟环境

# ---- valgrind（可选）----
_sd_deps="$_sd_root/.deps"
_sd_vg_activate() {
  if [ -x "$_sd_deps/root/usr/bin/valgrind" ]; then
    export PATH="$_sd_deps/root/usr/bin:$PATH"
    export VALGRIND_LIB="$_sd_deps/root/usr/libexec/valgrind"
  fi
}
# 解包 .rpm 到 .deps/root：优先 rpm2cpio | cpio，其次 bsdtar
_sd_rpm_unpack_ok() { { command -v rpm2cpio && command -v cpio; } >/dev/null 2>&1 || command -v bsdtar >/dev/null 2>&1; }
_sd_rpm_unpack() {
  if command -v rpm2cpio >/dev/null 2>&1 && command -v cpio >/dev/null 2>&1; then
    ( cd "$_sd_deps/root" && rpm2cpio "$1" | cpio -idm --quiet 2>/dev/null )
  else
    bsdtar -xf "$1" -C "$_sd_deps/root"
  fi
}
_sd_vg_activate
if ! command -v valgrind >/dev/null 2>&1; then
  if command -v apt-get >/dev/null 2>&1 && command -v dpkg >/dev/null 2>&1; then
    if [ "$LOCAL_DEPS" = 1 ]; then
      echo "  - valgrind 缺失，下载 .deb 并解包到项目内 .deps/（不需要 root）"
      mkdir -p "$_sd_deps/debs" "$_sd_deps/root"
      if ( cd "$_sd_deps/debs" && apt-get download valgrind >/dev/null ); then
        dpkg -x "$_sd_deps"/debs/valgrind_*.deb "$_sd_deps/root"
        _sd_vg_activate
      else
        echo "    valgrind 下载失败，跳过缓存分析（也可 sudo apt install valgrind）"
      fi
    fi
  elif command -v dnf >/dev/null 2>&1; then
    if [ "$LOCAL_DEPS" = 1 ]; then
      if _sd_rpm_unpack_ok; then
        echo "  - valgrind 缺失，下载 .rpm 并解包到项目内 .deps/（不需要 root）"
        mkdir -p "$_sd_deps/rpms" "$_sd_deps/root" "$_sd_deps/dnf-cache" "$_sd_deps/dnf-log"
        # 非 root 下 dnf4 会在 /var/tmp 建 dnf-<用户>-* 锁目录（位置不可配置）：记下运行前已有的，结束后只删新出现的空目录
        _sd_user=$(id -un)
        _sd_locks_before=$(find /var/tmp -maxdepth 1 -type d -name "dnf-$_sd_user-*" -user "$_sd_user" 2>/dev/null | sort)
        # skip_if_unavailable=True：某个无关仓库不可用（如第三方仓库的签名密钥不在项目内的新缓存里）时跳过它，不让整条命令失败
        _sd_dnf_ok=0
        dnf download -q --setopt=cachedir="$_sd_deps/dnf-cache" --setopt=logdir="$_sd_deps/dnf-log" \
          --setopt=skip_if_unavailable=True --destdir "$_sd_deps/rpms" valgrind >/dev/null 2>&1 && _sd_dnf_ok=1
        while IFS= read -r _sd_d; do
          [ -n "$_sd_d" ] || continue
          grep -qxF "$_sd_d" <<< "$_sd_locks_before" && continue
          find "$_sd_d" -depth -type d -user "$_sd_user" -empty -delete 2>/dev/null
          [ -e "$_sd_d" ] && echo "    注意：$_sd_d 中仍有文件，未删除，请手动检查"
        done < <(find /var/tmp -maxdepth 1 -type d -name "dnf-$_sd_user-*" -user "$_sd_user" 2>/dev/null | sort)
        if [ "$_sd_dnf_ok" = 1 ] && ls "$_sd_deps"/rpms/valgrind-[0-9]*.rpm >/dev/null 2>&1; then
          for _sd_rpm in "$_sd_deps"/rpms/valgrind-[0-9]*.rpm; do _sd_rpm_unpack "$_sd_rpm"; done
          _sd_vg_activate
          command -v valgrind >/dev/null 2>&1 || echo "    解包后仍找不到 valgrind，跳过缓存分析（也可 sudo dnf install valgrind）"
        else
          echo "    dnf download 失败，跳过缓存分析（也可 sudo dnf install valgrind）"
        fi
      else
        echo "  - valgrind 缺失，且缺少解包工具（rpm2cpio + cpio 或 bsdtar），跳过缓存分析；如需缓存分析请执行：sudo dnf install valgrind"
      fi
    fi
  else
    echo "  - valgrind 缺失，将跳过缓存分析；如需缓存分析请用系统包管理器安装 valgrind"
  fi
fi
