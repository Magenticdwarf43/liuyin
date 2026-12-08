#!/usr/bin/env python3
"""Sample one process without attaching an instrument. CPU is relative to one core."""
import argparse
import json
import statistics
import subprocess
import time
from pathlib import Path


def cpu_seconds(value):
    fields = value.split(':')
    return sum(float(part) * 60 ** power for power, part in enumerate(reversed(fields)))


assert cpu_seconds('1:02.50') == 62.5
assert cpu_seconds('1:00:01.25') == 3601.25
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('pid', type=int)
parser.add_argument('label')
parser.add_argument('output', type=Path)
parser.add_argument('--seconds', type=int, default=30)
args = parser.parse_args()
if not 5 <= args.seconds <= 3600 or args.pid <= 0:
    parser.error('Use a positive PID and 5–3600 seconds.')
samples = []
for index in range(args.seconds + 1):
    if index:
        time.sleep(1)
    row = subprocess.check_output(['ps', '-p', str(args.pid), '-o', 'time=,rss='], text=True).split()
    if len(row) != 2:
        raise SystemExit('The process exited before measurement finished.')
    samples.append({'time': time.monotonic(), 'cpu_seconds': cpu_seconds(row[0]), 'rss_kib': int(row[1])})
duration = samples[-1]['time'] - samples[0]['time']
result = {
    'label': args.label,
    'pid': args.pid,
    'duration_s': duration,
    'cpu_one_core_percent': 100 * (samples[-1]['cpu_seconds'] - samples[0]['cpu_seconds']) / duration,
    'rss_mean_mib': statistics.mean(s['rss_kib'] for s in samples) / 1024,
    'rss_peak_mib': max(s['rss_kib'] for s in samples) / 1024,
    'samples': samples,
}
args.output.parent.mkdir(parents=True, exist_ok=True)
args.output.write_text(json.dumps(result, indent=2) + '\n')
print(json.dumps({k: v for k, v in result.items() if k != 'samples'}, ensure_ascii=False))
