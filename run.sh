#!/usr/bin/env bash
# =====================================================================
# run.sh —— 一键复现：检查环境 → 编译 → 计时 → 正确性验证 → 缓存分析 → 汇总出图
# 用法:  ./run.sh            （默认 4096x4096 图像，每个版本计时 5 次取中位数）
# 可选环境变量:
#   SIZE=4096        图像边长
#   REPS=5           每个版本的计时次数（另有 1 次热身不计入）
#   CACHE_SIZE=1024  缓存模拟（valgrind）时使用的较小图像边长
#   SKIP_CACHE=1     跳过缓存分析（跳过时会删除 results/$MACHINE/ 里旧的 cache.csv 和 cache_misses.png）
#   LOCAL_DEPS=0     不在项目内 .deps/ 自动准备 valgrind（只用系统已有的）
#   MACHINE=名字     本次结果的目录名，默认 local-$(uname -m)；原始数据写到 data/raw/$MACHINE/，结果写到 results/$MACHINE/
#                    （仓库自带的数据在 machine-b-x86/、machine-c-arm/，用同名 MACHINE 重跑会覆盖它们）
# 必需工具：gcc（含 OpenMP）、make、python3、uv（Python 依赖由 uv 装在项目内 .venv/）。
# 支持 x86_64 与 aarch64：编译选项由 Makefile 按 uname -m 自动选择。
# 多线程固定扫描 1、2、4、8、16 线程，超过本机逻辑核数（nproc）的跳过。
# =====================================================================
set -euo pipefail
cd "$(dirname "$0")"

# 0 侵入：本脚本及其子进程（gcc、uv、dnf、python 等）的临时文件、缓存、状态、数据目录都放在项目目录内，
# 跑完删除项目目录即可清理干净。XDG_CONFIG_HOME 不改（只读取用户配置，不写入）。
mkdir -p .tmp .xdg/cache .xdg/state .xdg/data
export TMPDIR="$PWD/.tmp" XDG_CACHE_HOME="$PWD/.xdg/cache" XDG_STATE_HOME="$PWD/.xdg/state" \
       XDG_DATA_HOME="$PWD/.xdg/data" PYTHONDONTWRITEBYTECODE=1

SIZE=${SIZE:-4096}
REPS=${REPS:-5}
CACHE_SIZE=${CACHE_SIZE:-1024}
NPROC=$( (command -v nproc >/dev/null && nproc) || getconf _NPROCESSORS_ONLN || echo 1)
SKIP_CACHE=${SKIP_CACHE:-0}
TOL=1e-3                      # 正确性容差（像素取值范围 0..255）
MACHINE=${MACHINE:-local-$(uname -m)}
case "$MACHINE" in
  ''|*[!A-Za-z0-9._-]*|.|..) echo "MACHINE 只能包含字母、数字和 . _ -：$MACHINE"; exit 1 ;;
esac
BIN=bin
RAW=data/raw/$MACHINE
RES=results/$MACHINE
OUT=$(mktemp -d "$TMPDIR/conv-opt-out.XXXXXX")   # 输出图像较大（每个 SIZE^2*4 字节），验证后删除
mkdir -p "$RAW" "$RES"
trap 'rm -rf "${OUT:?}"; find .tmp .xdg -depth -type d -empty -delete 2>/dev/null || true' EXIT

log() { printf '\n==> %s\n' "$*"; }

# ---------------- 1. 前置条件检查 ----------------
log "1/7 检查前置条件"
ARCH=$(uname -m)
if command -v apt-get >/dev/null 2>&1; then PKG_HINT_CC="sudo apt install build-essential"; PKG_HINT_PY="sudo apt install python3"
elif command -v dnf >/dev/null 2>&1; then PKG_HINT_CC="sudo dnf install gcc make"; PKG_HINT_PY="sudo dnf install python3"
else PKG_HINT_CC="用系统包管理器安装 gcc、make"; PKG_HINT_PY="用系统包管理器安装 python3"; fi
need() { command -v "$1" >/dev/null 2>&1 || { echo "缺少必需工具: $1  ($2)"; exit 1; }; }
need gcc   "$PKG_HINT_CC"
need make  "$PKG_HINT_CC"
need python3 "$PKG_HINT_PY"
echo 'int main(void){return 0;}' > "$OUT/omp.c"
gcc -fopenmp "$OUT/omp.c" -o "$OUT/omp" 2>/dev/null || { echo "gcc 不支持 -fopenmp（需要 libgomp）"; exit 1; }
# 依赖只装在项目目录内：matplotlib 由 uv 装进 .venv/（必需，没有 uv 则退出）；valgrind 可选（apt 系统可解包到 .deps/）
source scripts/setup_deps.sh
HAVE_MPL=0; python3 -c 'import matplotlib' 2>/dev/null && HAVE_MPL=1
HAVE_VG=0; command -v valgrind >/dev/null 2>&1 && HAVE_VG=1
echo "arch: $ARCH | gcc: ok | make: ok | python3: ok | OpenMP: ok | uv: ok"
echo "matplotlib: $([ $HAVE_MPL = 1 ] && echo 有 || echo '无（跳过出图）')"
echo "valgrind: $([ $HAVE_VG = 1 ] && echo 有 || echo '无（跳过缓存分析）')"

# ---------------- 2. 记录环境 ----------------
log "2/7 记录实验环境 -> $RES/environment.txt"
{
  echo "machine: $MACHINE"
  echo "date: $(date -u '+%Y-%m-%d %H:%M:%S UTC')"
  echo "kernel: $(uname -srm)"
  if [ -r /etc/os-release ]; then echo "os: $(. /etc/os-release; echo "$PRETTY_NAME")"; fi
  if grep -q -i microsoft /proc/version 2>/dev/null; then echo "wsl: yes"; fi
  echo "arch: $ARCH"
  CPU_MODEL=$(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2- | sed 's/^ //' || true)
  if [ -z "$CPU_MODEL" ] && command -v lscpu >/dev/null; then   # ARM 的 /proc/cpuinfo 没有 model name
    CPU_MODEL=$(lscpu | sed -n 's/^Model name: *//p' | head -1)
  fi
  echo "cpu: $CPU_MODEL"
  echo "logical_cpus: $NPROC"
  if command -v lscpu >/dev/null; then lscpu | grep -E '^(Thread|Core|Socket|L1d|L2|L3|Hypervisor)' | sed 's/  */ /g'; fi
  echo "mem: $(grep MemTotal /proc/meminfo | awk '{printf "%.1f GiB", $2/1048576}')"
  echo "gcc: $(gcc --version | head -1)"
  echo "make: $(make --version | head -1)"
  echo "python3: $(python3 --version 2>&1)"
  echo "uv: $(uv --version)"
  if [ $HAVE_MPL = 1 ]; then echo "matplotlib: $(python3 -c 'import matplotlib;print(matplotlib.__version__)')"; fi
  if [ $HAVE_VG = 1 ]; then echo "valgrind: $(valgrind --version)$( [ -n "${VALGRIND_LIB:-}" ] && echo ' (project-local .deps/)')"; fi
  if [[ "$(command -v python3)" == "$PWD/.venv/"* ]]; then echo "python_env: uv venv (project-local .venv/)"; fi
  echo "loadavg_at_start: $(cut -d' ' -f1-3 /proc/loadavg)"
  echo "params: SIZE=$SIZE REPS=$REPS CACHE_SIZE=$CACHE_SIZE THREADS=1,2,4,8,16(<=nproc) TOL=$TOL"
} > "$RES/environment.txt"
cat "$RES/environment.txt"

# ---------------- 3. 编译 ----------------
log "3/7 编译所有版本"
make clean >/dev/null
make
cp "$BIN/vec_report.txt" "$RES/vec_report.txt"

# ---------------- 4. 计时 + 正确性验证 ----------------
log "4/7 计时（${SIZE}x${SIZE}，每版本 $REPS 次）并逐像素验证"
TIMING="$RAW/timing_raw.csv"
VERIFY="$RES/verify.csv"
echo "label,algo,build,threads,size,ksize,rep,seconds,checksum" > "$TIMING"
echo "label,max_abs_err,mean_abs_err,over_tol,total,result" > "$VERIFY"

export OMP_PROC_BIND=close OMP_PLACES=cores
run() {   # run <label> <binary> <algo> [threads]
  local label=$1 bin=$2 algo=$3 th=${4:-1}
  echo "  - $label"
  OMP_NUM_THREADS=$th "$BIN/$bin" "$algo" "$SIZE" "$REPS" "$label" "$OUT/$label.bin" | tee -a "$TIMING" | sed 's/^/      /'
  if [ "$label" != "v0_naive2d_O0" ]; then
    printf '%s,' "$label" >> "$VERIFY"
    "$BIN/verify" "$OUT/v0_naive2d_O0.bin" "$OUT/$label.bin" "$TOL" >> "$VERIFY" || { echo "正确性验证失败: $label"; tail -1 "$VERIFY"; exit 1; }
    rm -f "${OUT:?}/${label:?}.bin"
  fi
}
# 主线：每一步只改变一个因素
run v0_naive2d_O0         conv_O0        naive2d     # 基线
run v1_sepcol_O0          conv_O0        sep_col     # 优化1a 算法：可分离卷积 49→14 次乘加
run v2_seprow_O0          conv_O0        sep_row     # 优化1b 访存：纵向改为按行遍历
run v3_seprow_O2          conv_O2        sep_row     # 优化2a 编译器：-O2
run v4_seprow_O3_novec    conv_O3_novec  sep_row     # 优化2b 编译器：-O3 -march=native，关闭向量化
run v5_seprow_O3_simd     conv_O3_native sep_row     # 优化2c SIMD：打开自动向量化
# 多核：固定 1、2、4、8、16 线程，超过本机逻辑核数的跳过
for t in 1 2 4 8 16; do
  if [ "$t" -gt "$NPROC" ]; then echo "  - v6_omp_t$t 跳过（本机只有 $NPROC 个逻辑核）"; continue; fi
  run "v6_omp_t$t" conv_omp sep_row "$t"
done
# 消融对照：只开编译优化、不改算法
run x_naive2d_O3_simd     conv_O3_native naive2d
echo "验证结果:"; cat "$VERIFY"

# ---------------- 5. 缓存/微架构分析 ----------------
log "5/7 缓存分析"
CACHE="$RES/cache.csv"
CACHE_PNG="$RES/cache_misses.png"
# 跳过缓存分析时删除旧的缓存结果和图，避免与本次计时结果混在一起
# 注：valgrind 无法执行 AVX-512 等较新指令，因此缓存分析不包含 -march=native 版本，用 -O2 版本代表编译优化后的情况
CFGS=("v0_naive2d_O0 conv_O0 naive2d" "v1_sepcol_O0 conv_O0 sep_col" "v2_seprow_O0 conv_O0 sep_row" "v3_seprow_O2 conv_O2 sep_row")
if [ "$SKIP_CACHE" = 1 ]; then
  echo "已跳过（SKIP_CACHE=1），删除旧的 cache.csv 和 cache_misses.png"; rm -f "$CACHE" "$CACHE_PNG"
elif [ $HAVE_VG = 1 ]; then
  rm -f "$CACHE_PNG"   # 旧图删掉，由第 7 步按本次 cache.csv 重新生成
  echo "valgrind cachegrind 模拟（${CACHE_SIZE}x${CACHE_SIZE}，D1=32KiB/8路，LL=8MiB/16路，64B 行）"
  echo "tool,label,size,event,value" > "$CACHE"
  for cfg in "${CFGS[@]}"; do
    set -- $cfg
    echo "  - $1"
    valgrind --tool=cachegrind --cache-sim=yes --D1=32768,8,64 --I1=32768,8,64 --LL=8388608,16,64 \
      --cachegrind-out-file=/dev/null "$BIN/$2" "$3" "$CACHE_SIZE" 1 "$1" > /dev/null 2> "$OUT/cg.txt" \
      || { echo "    valgrind 运行失败，跳过 $1"; continue; }
    awk -v l="$1" -v s="$CACHE_SIZE" '
      /I *refs:/      {gsub(/,/,"",$4); print "cachegrind," l "," s ",I_refs," $4}
      /D *refs:/      {gsub(/,/,"",$4); print "cachegrind," l "," s ",D_refs," $4}
      /D1 *misses:/   {gsub(/,/,"",$4); print "cachegrind," l "," s ",D1_misses," $4}
      /LLd *misses:/  {gsub(/,/,"",$4); print "cachegrind," l "," s ",LLd_misses," $4}' "$OUT/cg.txt" >> "$CACHE"
  done
else
  echo "未找到 valgrind，跳过缓存分析（不影响计时与验证），删除旧的 cache.csv 和 cache_misses.png"; rm -f "$CACHE" "$CACHE_PNG"
fi
if [ -f "$CACHE" ]; then cat "$CACHE"; fi

# ---------------- 6. 汇总 ----------------
log "6/7 汇总 -> $RES/summary.csv, $RES/summary.md"
python3 scripts/analyze.py "$TIMING" "$RES"

# ---------------- 7. 出图 ----------------
log "7/7 出图"
if [ $HAVE_MPL = 1 ]; then
  python3 scripts/plot.py "$RES"
else
  echo "未安装 matplotlib，跳过出图（pip install matplotlib 后重跑 python3 scripts/plot.py $RES）"
fi
log "完成。原始数据: $RAW/  结果: $RES/"
