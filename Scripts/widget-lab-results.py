"""Export only deliberate fixture attachments. Require actual test cases, not a green build."""
from pathlib import Path
import json
import re
import shutil
import sys

root = Path(sys.argv[1])
out = Path("evidence")
for test in json.loads((root / "manifest.json").read_text()):
    for item in test["attachments"]:
        match = re.match(r"^(lab-[a-z-]+)(?:_[A-Za-z0-9_-]+)?\.(png|txt)$", item["suggestedHumanReadableName"])
        if not match:
            continue
        dest = out / (match.group(1) + "." + match.group(2))
        src = root / item["exportedFileName"]
        if dest.exists() or src.resolve().parent != root.resolve():
            raise ValueError(dest)
        if dest.suffix == ".png" and not src.read_bytes().startswith(b"\x89PNG\r\n\x1a\n"):
            raise ValueError(src)
        shutil.copyfile(src, dest)


def cases(node):
    if node.get("nodeType") == "Test Case":
        yield node
    for child in node.get("children", []):
        yield from cases(child)


nodes = json.loads((out / "tests.json").read_text())["testNodes"]
runs = [case for node in nodes for case in cases(node)]
results = {case.get("nodeIdentifier", case["name"]): case["result"] for case in runs}
print(results)
(out / "verdicts.json").write_text(json.dumps(results, indent=2) + "\n")
unit = [r for name, r in results.items() if "WidgetLabTests/" in name]
for test in ("testTimelineSwitchesAndDropsIdentityAtExpiry", "testRouteAllowsOnlyFixedTodayAction"):
    if [r for name, r in results.items() if "WidgetLabTests/" in name and test in name] != ["Passed"]:
        raise SystemExit("missing or failing " + test)
if set(unit) != {"Passed"}:
    raise SystemExit("missing or failing timeline tests")
for key, required in (("testDirectURL", ["invalid-url", "direct-url"]),
                      ("testHomeWidget", ["installed", "studio", "gallery-entry", "widget-tap"])):
    statuses = [r for name, r in results.items() if key in name]
    if key == "testHomeWidget" and statuses == ["Skipped"]:
        print("::warning::SpringBoard automation incomplete; desktop behavior is NOT verified")
        continue
    if statuses != ["Passed"] or not all((out / ("lab-" + n + ".png")).exists() for n in required):
        raise SystemExit("missing evidence or failing probe " + key)
