/*
 * verify.c —— 正确性验证：逐像素比较优化版本与基线输出
 * 用法: ./verify <ref.bin> <test.bin> <tolerance>
 * 输出: max_abs_err,mean_abs_err,count_over_tol,total,PASS|FAIL
 */
#include <stdio.h>
#include <stdlib.h>
#include <math.h>

static float *load(const char *p, long *n) {
    FILE *f = fopen(p, "rb");
    if (!f) { perror(p); exit(2); }
    fseek(f, 0, SEEK_END); long b = ftell(f); fseek(f, 0, SEEK_SET);
    float *d = malloc(b);
    if (!d || fread(d, 1, b, f) != (size_t)b) { fprintf(stderr, "read %s failed\n", p); exit(2); }
    fclose(f); *n = b / (long)sizeof(float);
    return d;
}

int main(int argc, char **argv) {
    if (argc < 4) { fprintf(stderr, "usage: %s ref.bin test.bin tol\n", argv[0]); return 2; }
    long na, nb; float *a = load(argv[1], &na), *b = load(argv[2], &nb);
    double tol = atof(argv[3]);
    if (na != nb) { printf("nan,nan,%ld,%ld,FAIL\n", na, na); return 1; }
    double mx = 0, sum = 0; long over = 0;
    for (long i = 0; i < na; i++) {
        double d = fabs((double)a[i] - (double)b[i]);
        if (!(d <= tol)) over++;          /* NaN 也算不通过 */
        if (d > mx) mx = d;
        sum += d;
    }
    printf("%.3e,%.3e,%ld,%ld,%s\n", mx, sum / na, over, na, over ? "FAIL" : "PASS");
    return over ? 1 : 0;
}
