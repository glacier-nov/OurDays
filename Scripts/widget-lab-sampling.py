"""Independent capture on a fresh lab simulator, even if its UI test loses accessibility."""
from pathlib import Path
import json
import os
import re
import subprocess
import sys
import time

folder = Path(os.environ["RUNNER_TEMP"]) / "lab-frames"
folder.mkdir(exist_ok=True)


def observe():
    # Capture only the simulator created for this fixture. Never capture the host.
    while True:
        begin = time.time()
        out = folder / (str(time.time_ns()) + ".png")
        try:
            result = subprocess.run(["xcrun", "simctl", "io", os.environ["UDID"], "screenshot", str(out)],
                                    timeout=12, capture_output=True)
        except subprocess.TimeoutExpired:
            continue
        if result.returncode == 0 and out.is_file():
            out.with_suffix(".json").write_text(json.dumps([begin, time.time()]))
        time.sleep(7)


def collect():
    evidence = Path("evidence")
    markers = (evidence / "markers.txt").read_text()
    starts = re.findall(r"timeline prepared start=([0-9.]+)", markers)
    if not starts:
        print("No WidgetKit timeline marker. No host captures exported.")
        return
    start = float(starts[-1])
    frames = [(json.loads(f.read_text()), f.with_suffix(".png")) for f in folder.glob("*.json")]
    frames = sorted((times, f) for times, f in frames if start < times[0] < start + 130)
    selected = {}
    for key, target in (("first", 25), ("early", 53), ("late", 67), ("last", 86)):
        if not frames:
            break
        times, file = min(frames, key=lambda item: abs(sum(item[0])/2 - start - target))
        if abs(sum(times)/2 - start - target) > 12:
            continue
        frames.remove((times, file))
        name = "independent-" + key + ".png"
        (evidence / name).write_bytes(file.read_bytes())
        selected[name] = times
    (evidence / "capture-times.json").write_text(json.dumps(dict(start=start, frames=selected), indent=2)+"\n")


if __name__ == "__main__":
    {"observe": observe, "collect": collect}[sys.argv[1]]()
