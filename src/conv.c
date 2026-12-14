/*
 * conv.c —— 高斯模糊（二维卷积）性能优化实验程序
 *
 * 同一份源码包含三种算法实现，通过不同编译选项构建出多个可执行文件，
 * 从而分别考察「算法/访存层」「编译器/SIMD 层」「多核层」的优化效果。
 *
 *   naive2d : 基线。直接二维卷积，每个像素 K*K 次乘加，每个抽头都做边界判断。
 *   sep_col : 可分离卷积（先横向一维、再纵向一维，每像素 2K 次乘加），
 *             但纵向一遍按「列」遍历（x 外层、y 内层），访存跨步 = 一整行，缓存不友好。
 *   sep_row : 可分离卷积，纵向一遍改为按「行」遍历（y 外层、x 内层），
 *             连续访存、内层循环无分支，便于编译器自动向量化；
 *             外层循环带 OpenMP 指令，用 -fopenmp 编译时按行并行。
 *
 * 用法: ./conv_<build> <algo> <size> <reps> <label> [out.bin]
 *   每次运行先热身 1 次，再计时 reps 次，每次输出一行 CSV：
 *   label,algo,build,threads,size,ksize,rep,seconds,checksum
 * 边界处理: 钳位（clamp-to-edge）。核: 7 抽头高斯，sigma = 1.5。
 */
#define _POSIX_C_SOURCE 199309L
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <time.h>
#include <stdint.h>
#ifdef _OPENMP
#include <omp.h>
#endif

#ifndef BUILD_NAME
#define BUILD_NAME "unknown"
#endif

#define KSIZE 7
#define R (KSIZE / 2)
#define SIGMA 1.5

static float k1[KSIZE];          /* 一维核 */
static float k2[KSIZE * KSIZE];  /* 二维核 = 一维核外积 */

static void make_kernel(void) {
    double s = 0.0, t[KSIZE];
    for (int i = 0; i < KSIZE; i++) {
        double d = i - R;
        t[i] = exp(-(d * d) / (2.0 * SIGMA * SIGMA));
        s += t[i];
    }
    for (int i = 0; i < KSIZE; i++) k1[i] = (float)(t[i] / s);
    for (int i = 0; i < KSIZE; i++)
        for (int j = 0; j < KSIZE; j++) k2[i * KSIZE + j] = k1[i] * k1[j];
}

/* 纯整数运算生成确定性的合成灰度图（0..255），不依赖外部数据集 */
static void make_image(float *img, int n) {
    for (int y = 0; y < n; y++)
        for (int x = 0; x < n; x++) {
            uint32_t h = (uint32_t)x * 73856093u ^ (uint32_t)y * 19349663u;
            h ^= h >> 13; h *= 0x5bd1e995u; h ^= h >> 15;
            int base = ((x / 64 + y / 64) & 1) ? 160 : 64;   /* 棋盘格 */
            int grad = (x + y) * 64 / (2 * n);                 /* 渐变 */
            int noise = (int)(h & 31) - 16;                    /* 噪声 */
            int v = base + grad + noise;
            if (v < 0) v = 0;
            if (v > 255) v = 255;
            img[(size_t)y * n + x] = (float)v;
        }
}

static inline int clampi(int v, int lo, int hi) { return v < lo ? lo : (v > hi ? hi : v); }

/* ---------- 基线：直接二维卷积 ---------- */
static void conv_naive2d(const float *in, float *out, int n) {
    for (int y = 0; y < n; y++)
        for (int x = 0; x < n; x++) {
            float s = 0.0f;
            for (int ky = 0; ky < KSIZE; ky++)
                for (int kx = 0; kx < KSIZE; kx++) {
                    int yy = clampi(y + ky - R, 0, n - 1);
                    int xx = clampi(x + kx - R, 0, n - 1);
                    s += k2[ky * KSIZE + kx] * in[(size_t)yy * n + xx];
                }
            out[(size_t)y * n + x] = s;
        }
}

/* ---------- 横向一维卷积（两种可分离实现共用） ---------- */
static void hpass(const float *in, float *tmp, int n) {
#pragma omp parallel for schedule(static)
    for (int y = 0; y < n; y++) {
        const float *row = in + (size_t)y * n;
        float *dst = tmp + (size_t)y * n;
        for (int x = 0; x < R; x++) {                      /* 左边界 */
            float s = 0.0f;
            for (int k = 0; k < KSIZE; k++) s += k1[k] * row[clampi(x + k - R, 0, n - 1)];
            dst[x] = s;
        }
        for (int x = R; x < n - R; x++) {                  /* 内部：无分支 */
            float s = 0.0f;
            for (int k = 0; k < KSIZE; k++) s += k1[k] * row[x + k - R];
            dst[x] = s;
        }
        for (int x = n - R; x < n; x++) {                  /* 右边界 */
            float s = 0.0f;
            for (int k = 0; k < KSIZE; k++) s += k1[k] * row[clampi(x + k - R, 0, n - 1)];
            dst[x] = s;
        }
    }
}

/* ---------- 可分离 + 纵向按列遍历（缓存不友好） ---------- */
static void conv_sep_col(const float *in, float *tmp, float *out, int n) {
    hpass(in, tmp, n);
    for (int x = 0; x < n; x++)            /* 列外层 */
        for (int y = 0; y < n; y++) {      /* 行内层：每次访问跨一整行 */
            float s = 0.0f;
            for (int k = 0; k < KSIZE; k++)
                s += k1[k] * tmp[(size_t)clampi(y + k - R, 0, n - 1) * n + x];
            out[(size_t)y * n + x] = s;
        }
}

/* ---------- 可分离 + 纵向按行遍历（缓存友好、可向量化、可并行） ---------- */
static void conv_sep_row(const float *in, float *tmp, float *out, int n) {
    hpass(in, tmp, n);
#pragma omp parallel for schedule(static)
    for (int y = 0; y < n; y++) {
        float *dst = out + (size_t)y * n;
        for (int x = 0; x < n; x++) dst[x] = 0.0f;
        for (int k = 0; k < KSIZE; k++) {
            const float *src = tmp + (size_t)clampi(y + k - R, 0, n - 1) * n;  /* 边界按行钳位 */
            const float w = k1[k];
            for (int x = 0; x < n; x++) dst[x] += w * src[x];               /* 连续、无分支 */
        }
    }
}

static double now(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec + ts.tv_nsec * 1e-9;
}

int main(int argc, char **argv) {
    if (argc < 5) {
        fprintf(stderr, "usage: %s <naive2d|sep_col|sep_row> <size> <reps> <label> [out.bin]\n", argv[0]);
        return 1;
    }
    const char *algo = argv[1];
    int n = atoi(argv[2]), reps = atoi(argv[3]);
    const char *label = argv[4];
    const char *outfile = argc > 5 ? argv[5] : NULL;
    int which = !strcmp(algo, "naive2d") ? 0 : !strcmp(algo, "sep_col") ? 1 : !strcmp(algo, "sep_row") ? 2 : -1;
    if (which < 0 || n < KSIZE || reps < 1) { fprintf(stderr, "bad arguments\n"); return 1; }

    size_t bytes = (size_t)n * n * sizeof(float);
    float *in = aligned_alloc(64, bytes), *tmp = aligned_alloc(64, bytes), *out = aligned_alloc(64, bytes);
    if (!in || !tmp || !out) { fprintf(stderr, "out of memory\n"); return 1; }
    make_kernel();
    make_image(in, n);
    memset(tmp, 0, bytes);
    memset(out, 0, bytes);

    int threads = 1;
#ifdef _OPENMP
    threads = omp_get_max_threads();
#endif
    for (int r = 0; r <= reps; r++) {      /* r = 0 为热身，不计入 */
        double t0 = now();
        if (which == 0) conv_naive2d(in, out, n);
        else if (which == 1) conv_sep_col(in, tmp, out, n);
        else conv_sep_row(in, tmp, out, n);
        double t = now() - t0;
        if (r == 0) continue;
        double cs = 0.0;
        for (size_t i = 0; i < (size_t)n * n; i++) cs += out[i];
        printf("%s,%s,%s,%d,%d,%d,%d,%.6f,%.4f\n", label, algo, BUILD_NAME, threads, n, KSIZE, r, t, cs);
        fflush(stdout);
    }
    if (outfile) {
        FILE *f = fopen(outfile, "wb");
        if (!f || fwrite(out, sizeof(float), (size_t)n * n, f) != (size_t)n * n) { perror(outfile); return 1; }
        fclose(f);
    }
    free(in); free(tmp); free(out);
    return 0;
}
