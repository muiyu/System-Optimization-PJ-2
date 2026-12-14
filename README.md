# 图像卷积（高斯模糊）性能优化

一个可一键复现的性能优化实验：对 4096×4096 灰度图做 7×7 高斯模糊，在算法 / 访存、编译器 / SIMD、多核三个层次上逐步优化，并逐像素验证每个版本的正确性。本文件说明仓库怎么用；**实验方法、结果、三台机器的对比分析和结论见 [`report/report.md`](report/report.md)。**

**环境与配置清单：** 三台机器的硬件和软件版本见报告 [§2.2 实验环境](report/report.md#22-实验环境)；依赖、安装和配置方法见下文「[依赖与安装](#依赖与安装)」和「[三台机器各自如何配置](#三台机器各自如何配置)」。

| 层次 | 优化 | 对应版本 |
|---|---|---|
| 算法 / 访存层 | 二维卷积拆成两次一维卷积（每像素 49 → 14 次乘加）；纵向一遍从按列遍历改为按行遍历 | v1、v2 |
| 编译器 / SIMD 层 | -O2；-O3 + 本机指令集（x86_64：-march=native；aarch64：-mcpu=native）；打开 / 关闭自动向量化做对照 | v3、v4、v5 |
| 多核层 | OpenMP 按行并行，1 到 16 线程（1、2、4、8、16，超过本机逻辑核数的跳过） | v6 |

## 目录结构

```
System-Optimization-PJ-2/
├── run.sh              一键复现脚本（检查环境、编译、计时、验证、缓存分析、汇总、出图）
├── Makefile            用同一份源码构建 5 个不同编译选项的可执行文件 + 验证工具（按架构选择本机指令集选项）
├── src/conv.c          三种算法实现：naive2d / sep_col / sep_row
├── src/verify.c        逐像素比较输出与基线的误差
├── scripts/analyze.py  汇总：中位数、加速比、并行效率
├── scripts/plot.py     出图（需要 matplotlib）
├── scripts/setup_deps.sh  准备依赖：uv 在 .venv/ 装固定版本 matplotlib（必需），项目内 valgrind（可选），由 run.sh 调用
├── report/report.md    研究报告
├── data/raw/           每台机器一个目录：机器 B 为 machine-b-x86/，机器 C 为 machine-c-arm/
│   └── <机器>/timing_raw.csv     【原始数据】每次计时的记录
└── results/            每台机器一个目录：machine-b-x86/、machine-c-arm/
    └── <机器>/
        ├── verify.csv            【中间数据】各版本与基线的逐像素比较
        ├── cache.csv             【中间数据】cachegrind 缓存模拟
        ├── vec_report.txt        【中间数据】gcc 向量化报告
        ├── environment.txt       【中间数据】运行环境记录
        ├── summary.csv/.md       【结果数据】中位时间、加速比、并行效率
        └── *.png                 【结果数据】加速比、OpenMP 扩展性、缓存未命中的图
```

`machine-b-x86/` 是机器 B（x86_64）的数据，`machine-c-arm/` 是机器 C（aarch64）的数据；机器 A 没有原始数据，不建目录。三台机器的介绍见报告 2.2 节。多线程的扫描范围为 1–16 线程；机器 B 的 `timing_raw.csv`、`verify.csv` 和 `environment.txt` 里还留有超出这个范围的记录，汇总、图和报告只取 1–16 线程。

## 依赖与安装

### 依赖清单

| 软件 | 用途 | 是否必需 | 已测试版本 |
|---|---|---|---|
| Linux（x86_64 或 aarch64），或 Windows 的 WSL2 | 运行环境 | 必需 | 见下文「三台机器各自如何配置」 |
| gcc（含 libgomp） | 编译 C 程序、OpenMP | 必需 | 11.4.0、14.4.1 |
| GNU make | 构建 | 必需 | 4.3、4.4.1 |
| python3 | 汇总数据 | 必需 | 3.10.12、3.12.15 |
| uv | 在项目内虚拟环境 `.venv/` 安装固定版本的 Python 依赖；**必需，不做回退**，没有则 `run.sh` 报错退出 | 必需 | 0.12.15 |
| matplotlib | 出图；一律由 uv 装进 `.venv/`，不使用系统 matplotlib | 必需（自动安装） | 3.10.9（`scripts/setup_deps.sh` 固定此版本） |
| valgrind | cachegrind 模拟缓存；没有则跳过缓存分析 | 可选 | 3.18.1、3.27.1 |

内存：默认参数约需 300 MB。`run.sh` 每次运行都会把实际环境自动记录到 `results/$MACHINE/environment.txt`。

### uv（必需）

Python 依赖（matplotlib==3.10.9）一律由 `scripts/setup_deps.sh` 用 [uv](https://docs.astral.sh/uv/) 安装在项目内虚拟环境 `.venv/`，版本固定，不使用系统里的 matplotlib；没有 uv 时 `run.sh` 报错退出并给出安装命令。安装 uv（x86_64 / aarch64 通用，装到 `~/.local/bin`）：

```bash
curl -LsSf https://astral.sh/uv/0.12.15/install.sh | sh
```

### 系统包

apt 系统（Ubuntu / Debian / WSL）：

```bash
sudo apt update
sudo apt install -y build-essential python3 valgrind
curl -LsSf https://astral.sh/uv/0.12.15/install.sh | sh
```

dnf 系统（Oracle Linux / RHEL / Fedora）：

```bash
sudo dnf install -y gcc make python3 valgrind   # valgrind 可省略：缺少时 run.sh 会尝试无 root 解包到项目内 .deps/
curl -LsSf https://astral.sh/uv/0.12.15/install.sh | sh
```

缺少 gcc、make 或 python3 时，`run.sh` 会按系统给出对应的 apt / dnf 安装命令并退出。

### valgrind 的取法（可选）

系统里已有 valgrind 就直接用。没有时，`scripts/setup_deps.sh` 不需要 root，只解包到项目内 `.deps/`（不运行安装脚本，不登记到包管理数据库），通过 `PATH`/`VALGRIND_LIB` 只对本次运行生效：

- **apt 系统（Debian / Ubuntu）：** `apt-get download` + `dpkg -x`。
- **dnf 系统（Oracle Linux / RHEL / Fedora）：** `dnf download` + `rpm2cpio | cpio`（或 `bsdtar`）。dnf 缓存和日志放在 `.deps/dnf-cache/`、`.deps/dnf-log/`；下载时设 `skip_if_unavailable=True`；结束后删除本次在 `/var/tmp` 新建的空锁目录（见「常见问题」）。dnf 分支已在 Oracle Linux 10.3（aarch64）上实测。
- 下载或解包工具不可用时（或其他系统），提示 `sudo apt install valgrind` / `sudo dnf install valgrind` 并跳过缓存分析。
- 设 `LOCAL_DEPS=0` 可关闭这一步，只用系统已有的 valgrind。

### 依赖只装在项目目录内

uv 使用系统 python3（不下载解释器），uv 缓存放在 `.uv-cache/`，matplotlib 缓存放在 `.mplconfig/`，valgrind 解包在 `.deps/`。`run.sh` 还把 `TMPDIR`、`XDG_CACHE_HOME`、`XDG_STATE_HOME`、`XDG_DATA_HOME` 指向项目内的 `.tmp/`、`.xdg/`，并设置 `PYTHONDONTWRITEBYTECODE=1`，让 gcc、uv、dnf、Python 的临时文件和缓存也留在项目内。不写系统目录、`/tmp`、`~/.local`、`~/.cache`、`~/.config`，也不改 shell 配置；删除项目目录（或 `.venv/ .uv-cache/ .deps/ .mplconfig/ .tmp/ .xdg/ bin/`）即可完全清理。这些目录已写进 `.gitignore`。

## 用法

### 一键运行

```bash
cd System-Optimization-PJ-2
chmod +x run.sh
./run.sh
```

默认参数在已测机器上约 2 分钟跑完（含首次准备依赖）。流程：检查前置条件 → 准备依赖 → 记录环境 → 编译 → 计时并逐像素验证 → 缓存分析 → 汇总 → 出图。

### run.sh 参数（环境变量）

| 变量 | 默认值 | 作用 |
|---|---|---|
| `SIZE` | 4096 | 图像边长 |
| `REPS` | 5 | 每个版本的计时次数（另有 1 次热身不计入） |
| `CACHE_SIZE` | 1024 | 缓存模拟（valgrind）时使用的较小图像边长 |
| `SKIP_CACHE` | 0 | 设为 1 跳过缓存分析（会删除 `results/$MACHINE/` 里旧的 `cache.csv` 和 `cache_misses.png`） |
| `LOCAL_DEPS` | 1 | 设为 0 不在项目内 `.deps/` 自动准备 valgrind（apt / dnf 均适用），只用系统已有的 |
| `MACHINE` | `local-$(uname -m)` | 本次运行的目录名：原始数据写到 `data/raw/$MACHINE/`，结果写到 `results/$MACHINE/`；只能包含字母、数字和 `. _ -` |

脚本内固定、不可通过环境变量修改的设置：正确性容差 `TOL=1e-3`；多线程扫描 1、2、4、8、16 线程（超过本机逻辑核数的跳过）；`OMP_PROC_BIND=close`、`OMP_PLACES=cores`。

```bash
SIZE=2048 REPS=3 ./run.sh      # 小一点的图像、少一点重复，快速试跑
SKIP_CACHE=1 ./run.sh          # 跳过缓存分析（同时删除旧的 cache.csv、cache_misses.png）
LOCAL_DEPS=0 ./run.sh          # 不在 .deps/ 自动准备 valgrind，只用系统已有的
MACHINE=machine-d-x86 ./run.sh # 结果写到 data/raw/machine-d-x86/ 和 results/machine-d-x86/
```

### 输出

| 文件 | 内容 |
|---|---|
| `data/raw/$MACHINE/timing_raw.csv` | 每次计时的原始数据 |
| `results/$MACHINE/summary.csv`、`summary.md` | 中位时间、加速比、并行效率等汇总 |
| `results/$MACHINE/verify.csv` | 每个版本与基线的逐像素比较结果 |
| `results/$MACHINE/cache.csv` | cachegrind 缓存模拟结果（跳过缓存分析时没有） |
| `results/$MACHINE/vec_report.txt` | gcc 向量化报告 |
| `results/$MACHINE/environment.txt` | 本次运行的环境记录（含 `machine` 和 `arch`） |
| `results/$MACHINE/*.png` | 加速比（`speedup_chain.png`）、OpenMP 扩展性（`omp_scaling.png`）、缓存未命中（`cache_misses.png`）的图 |

运行只写本次 `MACHINE` 对应的两个目录，同名目录里的文件会被覆盖。默认目录名 `local-$(uname -m)` 不会碰到仓库自带的 `machine-b-x86/`、`machine-c-arm/`；若用这两个名字重跑，会覆盖对应机器的数据，覆盖前如需保留请先备份。

### 逐步执行（不用一键脚本）

```bash
make                                              # 1. 编译，生成 bin/ 下的可执行文件和 bin/vec_report.txt（向量化报告）
./bin/conv_O0 naive2d 4096 5 v0 /tmp/ref.bin      # 2. 运行基线，保存输出作为参考
./bin/conv_O3_native sep_row 4096 5 v5 /tmp/v5.bin
./bin/verify /tmp/ref.bin /tmp/v5.bin 1e-3        # 3. 逐像素验证，输出最大误差和 PASS/FAIL
OMP_NUM_THREADS=4 ./bin/conv_omp sep_row 4096 5 v6_t4
```

`conv_*` 的参数：`<算法> <图像边长> <计时次数> <标签> [输出文件]`，每次计时输出一行 CSV：`label,algo,build,threads,size,ksize,rep,seconds,checksum`。

### 编译配置

| 可执行文件 | 编译选项（另加 `-std=c11 -Wall -Wextra -Wno-unknown-pragmas`） |
|---|---|
| `bin/conv_O0` | `-O0` |
| `bin/conv_O2` | `-O2` |
| `bin/conv_O3_novec` | `-O3 $(NATIVE) -fno-tree-vectorize` |
| `bin/conv_O3_native` | `-O3 $(NATIVE)`（同时输出向量化报告 `bin/vec_report.txt`） |
| `bin/conv_omp` | `-O3 $(NATIVE) -fopenmp` |
| `bin/verify` | `-O2` |

`$(NATIVE)` 的取值见下一节；可用 `make NATIVE=...` 覆盖。

## x86_64 与 aarch64 的区别

- `Makefile` 按 `uname -m` 自动选择本机指令集选项 `$(NATIVE)`：x86_64 为 `-march=native`（SIMD 为 AVX2 / AVX-512 等），aarch64 为 `-mcpu=native`（SIMD 为 NEON（128 位）/ SVE 等），其他架构为空。其余编译选项相同。`results/$MACHINE/environment.txt` 会记录 `arch`。
- aarch64 已在机器 C（Arm Neoverse-N1，Oracle Linux 10.3）上跑通完整流程，数据在 `data/raw/machine-c-arm/` 和 `results/machine-c-arm/`。
- 自动向量化的向量宽度以 `results/$MACHINE/vec_report.txt` 为准：已测的两台 x86 机器上 gcc 选用 32 字节 AVX2 向量，机器 C 上为 16 字节 NEON 向量。两类架构的 v4 → v5 加速比不宜直接横向比较（分析见报告 3.6、3.7 节）。
- valgrind 不能执行 AVX-512 等较新指令，ARM 上对 SVE 支持也不完整，所以两种架构的缓存模拟都只包含 v0–v3，不包含本机指令集版本。

## 常见问题

**没有 uv，run.sh 直接退出？** uv 是必需的，不做回退。按上文命令安装 uv 0.12.15 后重跑。

**dnf 下载 valgrind 时有仓库不可用？** 项目使用独立的 dnf 缓存目录（`.deps/dnf-cache/`），系统里启用的某个仓库可能因签名密钥或网络等原因不可用。系统 `dnf.conf` 中 `skip_if_unavailable=False` 时，一个仓库出错会让整条命令失败；脚本下载时设了 `skip_if_unavailable=True`，会跳过不可用的仓库继续下载。dnf 日志在 `.deps/dnf-log/dnf.log`。

**dnf 在 `/var/tmp` 留下目录？** 非 root 的 dnf4 会在 `/var/tmp` 建 `dnf-<用户>-*` 锁目录（位置不可配置）。脚本在 dnf 结束后删除本次新出现的、属于当前用户的空锁目录，运行前已有的不动；目录里仍有文件时只提示，不删除。

**跳过缓存分析后，旧的缓存图不见了？** 这是有意的。不论是 `SKIP_CACHE=1` 还是找不到 valgrind，`run.sh` 都会删除 `results/$MACHINE/` 里旧的 `cache.csv` 和 `cache_misses.png`，避免旧图与本次计时结果混在一起。有 valgrind 时也会先删旧图，再按本次 `cache.csv` 重画，即使 valgrind 运行失败也不会留下旧图。

**多线程只跑到 4 线程？** 线程数超过本机逻辑核数（`nproc`）的会跳过，例如 4 核机器只跑 1、2、4 线程。

**为什么缓存分析没有 v4–v6？** 见上一节最后一条：valgrind 不支持这些版本用到的指令。

**验证误差不为 0 是否正常？** 正常。可分离卷积与直接二维卷积只差浮点舍入顺序，容差为 1e-3（像素取值 0–255），实测最大误差约 1e-4。

## 复现步骤

1. 按「依赖与安装」装好 gcc、make、python3 和 uv（valgrind 可选）。
2. 克隆仓库后进入目录，运行 `./run.sh`（可按需设置上文的环境变量）。
3. 运行结束后查看 `results/$MACHINE/` 下的 `summary.md`（表格）、`*.png`（图）、`verify.csv`（验证）、`cache.csv`（缓存分析），原始数据在 `data/raw/$MACHINE/timing_raw.csv`。
4. 与报告第 3 节的结果对比。最好在空闲的独占机器上运行，多核结果受其他进程干扰小。

## 三台机器各自如何配置

三台机器的硬件和软件版本见报告 2.2 节，这里只说明各自的依赖是怎么准备的。

**机器 A（x86_64，Ubuntu 24.04.5，KVM 虚拟机）：** 使用早期版本的脚本运行（线程只扫描 1、2、4）。工具链为 gcc 13.3.0、Python 3.13、matplotlib 3.11.2、valgrind 3.22.0，安装方式没有记录；原始数据没有随仓库提供。

**机器 B（x86_64，Ubuntu 22.04.5 容器，多用户共享节点）：**
- 没有 root 权限。gcc 11.4.0、make 4.3、python3 3.10.12 为系统自带，uv 为系统已安装（0.12.15）。
- matplotlib 3.10.9 由 uv 装在项目内 `.venv/`。
- valgrind 3.18.1 由 `apt-get download` + `dpkg -x` 解包到项目内 `.deps/`。
- 线程扫描 1、2、4、8、16；OpenMP 只设置了 `OMP_PROC_BIND=close`，未设置 `OMP_PLACES`。

**机器 C（aarch64，Oracle Linux Server 10.3，空闲）：**
- gcc 14.4.1、make 4.4.1、python3 3.12.15 为系统自带；uv 0.12.15 用上文的官方安装命令装在 `~/.local/bin`。
- matplotlib 3.10.9 由 uv 装在项目内 `.venv/`。
- valgrind 3.27.1 由 `dnf download` 下载并解包到项目内 `.deps/`。缓存分析是在计时之后单独补跑的，计时没有重跑，所以 `results/machine-c-arm/environment.txt` 里没有 valgrind 这一行。
- 用现版脚本运行，4 核，8、16 线程按规则跳过；编译使用 `-mcpu=native`。
