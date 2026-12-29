"""Summarize the simulated display callbacks in ModTests/testCatalogScrolling."""
import argparse
import json
import math
import statistics
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("intervals", type=Path, help="Custos-ModTests/scroll-intervals.json")
args = parser.parse_args()
groups = json.loads(args.intervals.read_text())
# XCTest runs a warm-up invocation before the measured iterations.
if len(groups) != 6 or any(len(samples) < 5 for samples in groups):
    parser.error("expected one warm-up and five completed scrolls")
samples = sorted(t for group in groups[1:] for t in group)
if any(not math.isfinite(t) or t <= 0 for t in samples):
    parser.error("invalid display link interval")
print(f"{len(samples)} intervals from five scrolls, excluding warm-up")
print(f"median {statistics.median(samples):.2f} ms, p95 {samples[math.ceil(.95*len(samples))-1]:.2f} ms, "
      f"max {max(samples):.2f} ms, >50 ms {sum(t > 50 for t in samples)}")
