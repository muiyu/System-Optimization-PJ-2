# 同一份源码 src/conv.c，用不同编译选项构建，以隔离「编译器/SIMD」与「多核」两层的效果
CC      ?= gcc
COMMON  := -std=c11 -Wall -Wextra -Wno-unknown-pragmas
LDLIBS  := -lm
BIN     := bin

# 本机指令集选项按架构自动选择（可用 make NATIVE=... 覆盖）
#   x86_64 : -march=native（AVX2 / AVX-512 等）
#   aarch64: -mcpu=native（gcc 在 ARM 上推荐的写法；NEON / SVE 等）
#   其他   : 不加本机指令集选项
ARCH    := $(shell uname -m)
ifeq ($(ARCH),x86_64)
NATIVE  ?= -march=native
else ifeq ($(ARCH),aarch64)
NATIVE  ?= -mcpu=native
else
NATIVE  ?=
endif

TARGETS := $(BIN)/conv_O0 $(BIN)/conv_O2 $(BIN)/conv_O3_novec $(BIN)/conv_O3_native $(BIN)/conv_omp $(BIN)/verify

all: $(TARGETS)

$(BIN):
	mkdir -p $(BIN)

# 基线：不优化
$(BIN)/conv_O0: src/conv.c | $(BIN)
	$(CC) $(COMMON) -O0 -DBUILD_NAME='"O0"' -o $@ $< $(LDLIBS)

# 常规优化
$(BIN)/conv_O2: src/conv.c | $(BIN)
	$(CC) $(COMMON) -O2 -DBUILD_NAME='"O2"' -o $@ $< $(LDLIBS)

# 激进优化 + 本机指令集，但关闭自动向量化（用于单独衡量 SIMD 的贡献）
$(BIN)/conv_O3_novec: src/conv.c | $(BIN)
	$(CC) $(COMMON) -O3 $(NATIVE) -fno-tree-vectorize -DBUILD_NAME='"O3_novec"' -o $@ $< $(LDLIBS)

# 激进优化 + 本机指令集 + 自动向量化（同时输出向量化报告）
$(BIN)/conv_O3_native: src/conv.c | $(BIN)
	$(CC) $(COMMON) -O3 $(NATIVE) -fopt-info-vec-optimized=$(BIN)/vec_report.txt -DBUILD_NAME='"O3_native"' -o $@ $< $(LDLIBS)

# 在上一项基础上开启 OpenMP 多线程
$(BIN)/conv_omp: src/conv.c | $(BIN)
	$(CC) $(COMMON) -O3 $(NATIVE) -fopenmp -DBUILD_NAME='"omp"' -o $@ $< $(LDLIBS)

$(BIN)/verify: src/verify.c | $(BIN)
	$(CC) $(COMMON) -O2 -o $@ $< $(LDLIBS)

clean:
	rm -rf $(BIN)

.PHONY: all clean
