#!/usr/bin/env python3
"""汇总计时原始数据：每个版本取中位数，计算相对基线与相对上一步的加速比。"""
import csv, os, platform, statistics, sys

raw, res = sys.argv[1], sys.argv[2]
rows = list(csv.DictReader(open(raw)))
order, groups = [], {}
for r in rows:
    if r["label"] not in groups:
        order.append(r["label"]); groups[r["label"]] = []
    groups[r["label"]].append(r)

DESC = {
    "v0_naive2d_O0": "基线：直接二维卷积，-O0",
    "v1_sepcol_O0": "优化1a 算法：可分离卷积（纵向按列），-O0",
    "v2_seprow_O0": "优化1b 访存：纵向改为按行遍历，-O0",
    "v3_seprow_O2": "优化2a 编译器：-O2",
    "v4_seprow_O3_novec": "优化2b 编译器：-O3 -march=native，关闭向量化",
    "v5_seprow_O3_simd": "优化2c SIMD：-O3 -march=native 自动向量化",
    "x_naive2d_O3_simd": "消融对照：基线代码直接 -O3 -march=native",
}
# 本机指令集选项随架构不同（与 Makefile 一致）：x86_64 为 -march=native，aarch64 为 -mcpu=native
if platform.machine() == "aarch64":
    DESC = {k: v.replace("-march=native", "-mcpu=native") for k, v in DESC.items()}

def desc(l):
    if l.startswith("v6_omp_t"):
        return f"优化3 多核：OpenMP {l[8:]} 线程"
    return DESC.get(l, l)

base = statistics.median(float(r["seconds"]) for r in groups["v0_naive2d_O0"])
t1 = None
out, prev = [], None
for l in order:
    ts = [float(r["seconds"]) for r in groups[l]]
    med = statistics.median(ts)
    g = groups[l][0]
    if l == "v6_omp_t1":
        t1 = med
    # 主线 = v0..v5 加上 OpenMP 1 线程；其余线程数与消融对照不参与「相对上一步」
    main_chain = not l.startswith("x_") and not (l.startswith("v6_omp_t") and l != "v6_omp_t1")
    row = dict(label=l, description=desc(l), build=g["build"], threads=g["threads"], size=g["size"],
               reps=len(ts), median_s=med, min_s=min(ts), max_s=max(ts),
               stdev_s=statistics.stdev(ts) if len(ts) > 1 else 0.0,
               speedup_vs_base=base / med,
               speedup_vs_prev=(prev / med) if (prev and main_chain) else "",
               parallel_speedup=(t1 / med) if (t1 and l.startswith("v6_omp_t")) else "",
               checksum=g["checksum"])
    out.append(row)
    if main_chain:
        prev = med

fields = list(out[0].keys())
with open(os.path.join(res, "summary.csv"), "w", newline="") as f:
    w = csv.DictWriter(f, fieldnames=fields); w.writeheader(); w.writerows(out)

def fmt(v, p=2):
    return "" if v == "" else f"{v:.{p}f}"
lines = ["| 版本 | 说明 | 中位时间 (s) | 相对基线 | 相对上一步 |", "|---|---|---:|---:|---:|"]
for r in out:
    lines.append(f"| {r['label']} | {r['description']} | {r['median_s']:.4f} | {fmt(r['speedup_vs_base'],1)}x | "
                 + (f"{fmt(r['speedup_vs_prev'])}x" if r['speedup_vs_prev'] != "" else "") + " |")
omp = [r for r in out if r["label"].startswith("v6_omp_t")]
if omp:
    lines += ["", "| 线程数 | 中位时间 (s) | 并行加速比 | 并行效率 |", "|---:|---:|---:|---:|"]
    for r in omp:
        n = int(r["threads"])
        lines.append(f"| {n} | {r['median_s']:.4f} | {r['parallel_speedup']:.2f}x | {r['parallel_speedup']/n*100:.0f}% |")
open(os.path.join(res, "summary.md"), "w").write("\n".join(lines) + "\n")
print("\n".join(lines))
