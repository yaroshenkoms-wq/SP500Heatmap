#!/usr/bin/env python3
"""Непрерывная запись экрана симулятора до появления файла-стопа.
  simrec.py <udid> <файл.mp4> <файл-стоп> <файл-время>
В <файл-время> пишется время (epoch) строки «Recording started» — от него сборщик режет сцены.
Запись идёт только при изменениях экрана; SIG_DFL для SIGINT восстановлен (в фоновых заданиях shell он игнорируется)."""
import os, signal, subprocess, sys, threading, time
udid, out, stop, tfile = sys.argv[1:5]
p = subprocess.Popen(["xcrun", "simctl", "io", udid, "recordVideo", "--codec=h264", "--force", out],
                     stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True,
                     preexec_fn=lambda: signal.signal(signal.SIGINT, signal.SIG_DFL))
def watch():
    for line in p.stderr:
        if "Recording started" in line:
            open(tfile, "w").write(f"{time.time():.3f}\n")
threading.Thread(target=watch, daemon=True).start()
while not os.path.exists(stop):
    time.sleep(0.2)
p.send_signal(signal.SIGINT)
try:
    p.wait(timeout=120)
except subprocess.TimeoutExpired:
    p.kill(); sys.exit("запись не остановилась")
