#!/usr/bin/env python3
"""根据结果目录（results/<机器名>/）中的 summary.csv 与 cache.csv 画图（PNG）。图中文字用英文，避免缺中文字体。"""
import csv, os, sys
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.patches import Patch

res = sys.argv[1]
rows = list(csv.DictReader(open(os.path.join(res, "summary.csv"))))
SHORT = {"v0_naive2d_O0": "baseline\nnaive 2D -O0", "v1_sepcol_O0": "separable\n(col) -O0",
         "v2_seprow_O0": "separable\n(row) -O0", "v3_seprow_O2": "-O2",
         "v4_seprow_O3_novec": "-O3 native\nno-vec", "v5_seprow_O3_simd": "-O3 native\nSIMD"}
COLOR = {"v0": "#888888", "v1": "#4C72B0", "v2": "#4C72B0", "v3": "#DD8452",
         "v4": "#DD8452", "v5": "#DD8452", "v6": "#55A868"}

omp = [r for r in rows if r["label"].startswith("v6_omp_t")]
best = min(omp, key=lambda r: float(r["median_s"])) if omp else None
chain = [r for r in rows if r["label"] in SHORT] + ([best] if best else [])
names = [SHORT.get(r["label"], f"OpenMP\n{r['threads']} threads") for r in chain]
sp = [float(r["speedup_vs_base"]) for r in chain]
colors = [COLOR[r["label"][:2]] for r in chain]

fig, ax = plt.subplots(figsize=(10, 4.8))
bars = ax.bar(names, sp, color=colors)
ax.set_yscale("log"); ax.set_ylabel("speedup vs baseline (log scale)")
ax.set_title("Gaussian blur 7x7, %sx%s float image" % (chain[0]["size"], chain[0]["size"]))
for b, v in zip(bars, sp):
    ax.text(b.get_x() + b.get_width() / 2, v * 1.08, f"{v:.1f}x", ha="center", fontsize=9)
ax.set_ylim(0.5, max(sp) * 3)
ax.legend(handles=[Patch(color="#4C72B0", label="layer 1: algorithm / memory access"),
                   Patch(color="#DD8452", label="layer 2: compiler / SIMD"),
                   Patch(color="#55A868", label="layer 3: multicore (OpenMP)")], loc="upper left")
fig.tight_layout(); fig.savefig(os.path.join(res, "speedup_chain.png"), dpi=150)
print("saved", os.path.join(res, "speedup_chain.png"))

if omp:
    th = [int(r["threads"]) for r in omp]; ps = [float(r["parallel_speedup"]) for r in omp]
    fig, ax = plt.subplots(figsize=(5.5, 4.2))
    ax.plot(th, ps, "o-", label="measured"); ax.plot(th, th, "--", color="gray", label="ideal (linear)")
    ax.set_xlabel("threads"); ax.set_ylabel("speedup vs 1 thread"); ax.set_xticks(th)
    ax.set_title("OpenMP scaling"); ax.legend(); ax.grid(alpha=.3)
    fig.tight_layout(); fig.savefig(os.path.join(res, "omp_scaling.png"), dpi=150)
    print("saved", os.path.join(res, "omp_scaling.png"))

cpath = os.path.join(res, "cache.csv")
if os.path.exists(cpath):
    c = list(csv.DictReader(open(cpath)))
    if c:
        val = {}
        for r in c:
            try:
                val[(r["label"], r["event"])] = float(r["value"])
            except ValueError:
                pass
        labels = list(dict.fromkeys(r["label"] for r in c))
        key = "D1_misses"
        ylab = "L1 data cache misses (simulated by cachegrind)"
        xs = [l for l in labels if (l, key) in val]
        if xs:
            fig, ax = plt.subplots(figsize=(7, 4.2))
            ys = [val[(l, key)] / 1e6 for l in xs]
            bars = ax.bar([SHORT.get(l, l) for l in xs], ys, color="#4C72B0")
            for b, v in zip(bars, ys):
                ax.text(b.get_x() + b.get_width() / 2, v, f"{v:.1f}M", ha="center", va="bottom", fontsize=9)
            ax.set_ylabel(ylab + ", millions")
            ax.set_title("L1D misses, %sx%s image (warm-up + 1 run)" % (c[0]["size"], c[0]["size"]))
            fig.tight_layout(); fig.savefig(os.path.join(res, "cache_misses.png"), dpi=150)
            print("saved", os.path.join(res, "cache_misses.png"))
