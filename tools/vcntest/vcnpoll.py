#!/usr/bin/env python3
"""解码/编码运行期间持续轮询 VCN 计数器（PerformanceStatistics 是按周期滚动的，事后读不到）。"""
import subprocess, sys, re, time

KEYS = ["HWChannel VCN0Dec | Commands Submitted", "HWChannel VCN0Dec | Commands Completed",
        "HWChannel VCN0Enc | Commands Submitted", "HWChannel VCN0Enc | Commands Completed",
        "HWChannel VCN0EncLLQ | Commands Submitted"]

def snap():
    out = subprocess.run(["ioreg", "-rc", "IOAccelerator", "-w0"], capture_output=True, text=True).stdout
    d = {}
    for k in KEYS:
        vals = [int(m) for m in re.findall(r'"%s"=(\d+)' % re.escape(k), out)]
        d[k] = max(vals) if vals else 0
    return d

p = subprocess.Popen(["./vcntest2"] + sys.argv[1:], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
peak = dict.fromkeys(KEYS, 0)
while p.poll() is None:
    s = snap()
    for k in KEYS:
        peak[k] = max(peak[k], s[k])
    time.sleep(0.08)
out = p.stdout.read()
s = snap()
for k in KEYS:
    peak[k] = max(peak[k], s[k])
print(out.strip())
print("\n---- 运行期间 VCN 计数器峰值 ----")
for k in KEYS:
    print(f"  {k:44s} peak={peak[k]}")
