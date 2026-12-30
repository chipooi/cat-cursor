"""Compares two outputs of `CatCursor --trace`. The Mac and Windows must show the same cat doing the same things."""
import sys

def read(path):
    rows = {}
    for line in open(path, encoding="utf-8"):
        name, frame, values = line.rstrip("\n").split("|")
        rows[name, int(frame)] = [float(v) for v in values.split()]
    return rows

a, b = read(sys.argv[1]), read(sys.argv[2])
allowed = float(sys.argv[3]) if len(sys.argv) > 3 else 0.05
if a.keys() != b.keys():
    sys.exit(f"different frames: {len(a)} and {len(b)}")
worst = {}
for key, row in a.items():
    off = max(abs(x - y) for x, y in zip(row, b[key]))
    if off >= worst.get(key[0], (-1, 0))[0]:
        worst[key[0]] = (off, key[1])
for name, (off, frame) in sorted(worst.items(), key=lambda w: -w[1][0])[:8]:
    print(f"{name:20} {off:.6f} at frame {frame}")
bad = [n for n, (off, _) in worst.items() if off > allowed]
print(f"{len(a)} frames of {len(worst)} sessions, {len(bad)} differ by more than {allowed}")
sys.exit(1 if bad else 0)
