#!/bin/bash
# Run with bash dictate/measure-waveform.sh from a Terminal with microphone access.
set -eu

source_dir=$(cd "$(dirname "$0")" && pwd)
state=$(mktemp -d)
trap 'rm -rf "$state"' EXIT
swiftc -module-cache-path "$state/cache" -O "$source_dir/record-mic.swift" -o "$state/recorder"

python3 - "$state" <<'PY'
import math
import os
from pathlib import Path
import select
import statistics
import subprocess
import sys
import time

state = Path(sys.argv[1])
prefix = b"lavfi.astats.Overall.RMS_level="

def report(label, values):
    values = sorted(value for value in values if math.isfinite(value))
    if not values:
        print(f"  {label}: unavailable")
        return
    p95 = values[math.ceil(len(values) * 0.95) - 1]
    print(f"  {label}: mean {statistics.mean(values):.3f} ms, p95 {p95:.3f} ms, "
          f"max {values[-1]:.3f} ms (n={len(values)})")

def measure(mode, poll):
    capture = state / mode
    capture.mkdir()
    levels = capture / "levels"
    timing = capture / "timing"
    print(f"{mode}: clap or speak during the next 5 seconds.", flush=True)
    deliveries, gaps, reads = [], [], []
    pending = b""
    offset = 0
    last_turn = None
    period = 20_000_000
    with levels.open("wb") as log, timing.open("wb") as diagnostics, subprocess.Popen(
        [state / "recorder", capture, "--measure"],
        stdout=log if poll else subprocess.PIPE, stderr=diagnostics,
    ) as recorder:
        try:
            next_poll = time.monotonic_ns()
            deadline = next_poll + 5_000_000_000
            while time.monotonic_ns() < deadline and recorder.poll() is None:
                if poll:
                    time.sleep(max(0, next_poll - time.monotonic_ns()) / 1e9)
                else:
                    readable, _, _ = select.select([recorder.stdout], [], [], 0.05)
                    if not readable:
                        continue
                started = time.monotonic_ns()
                if poll:
                    next_poll += period
                    if next_poll <= started:
                        next_poll += ((started - next_poll) // period + 1) * period
                    with levels.open("rb") as reader:
                        size = reader.seek(0, os.SEEK_END)
                        reader.seek(offset)
                        data = reader.read(size - offset)
                        offset += len(data)
                else:
                    data = os.read(recorder.stdout.fileno(), 65536)
                    if not data:
                        break
                received = time.monotonic_ns()
                if last_turn is not None:
                    gaps.append((started - last_turn) / 1e6)
                last_turn = started
                reads.append((received - started) / 1e6)
                lines = (pending + data).split(b"\n")
                pending = lines.pop()
                stamps = [int(line.split()[-1]) for line in lines if line.startswith(prefix)]
                if stamps:
                    # The old Lua poll used only the newest reading in each batch.
                    deliveries.extend((received - stamp) / 1e6 for stamp in (stamps[-1:] if poll else stamps))
        finally:
            (capture / "stop").touch()
            try:
                status = recorder.wait(timeout=5)
            except subprocess.TimeoutExpired:
                recorder.kill()
                raise RuntimeError(f"{mode}: recording did not stop")
    rows = []
    for line in timing.read_text().splitlines():
        if line.startswith("TIMING "):
            rows.append([float(field) for field in line.split()[2:]])
        else:
            print(f"  {line}")
    if status or len(rows) < 2 or not deliveries:
        raise SystemExit(f"{mode}: recorder failed or yielded too few microphone samples")
    callbacks = sorted({row[0] for row in rows})
    if len(callbacks) < 2:
        raise SystemExit(f"{mode}: too few callbacks")
    duration = callbacks[-1] - callbacks[0]
    frame_counts = [row[1] for row in rows]
    print(f"  {(len(callbacks) - 1) / duration:.1f} callbacks/s, "
          f"{len(rows) * (len(callbacks) - 1) / (len(callbacks) * duration):.1f} readings/s, "
          f"{min(frame_counts):.0f}–{max(frame_counts):.0f} frames/callback at {rows[0][2]:.0f} Hz")
    report("(a) AudioQueue buffer start to callback", [row[3] for row in rows])
    report("(b) callback entry to completed level write", [row[4] for row in rows])
    report("(b) level formatting and write", [row[5] for row in rows])
    report("chunk end to completed level write", [row[6] for row in rows])
    report("(c) file poll cadence" if poll else "(c) pipe notification gap", gaps)
    report("(c) open/seek/read/close" if poll else "(c) pipe read", reads)
    report("(c) write start to newest file reading" if poll else "(c) write start to pipe reader", deliveries)

print("Standalone receiver timings approximate Lua transport. With DICTATE_MEASURE=1 in "
      "Hammerspoon's environment, its Console reports callback and canvas submission timings "
      "on release. Recorder timing rows go to mic.log for that run.")
measure("Before (20 ms file polling)", poll=True)
measure("After (stdout pipe)", poll=False)
PY
