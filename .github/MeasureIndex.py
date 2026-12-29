"""Run from checkout root with one scratch-directory argument; archive metrics.json only."""
import hashlib
import json
import platform
import subprocess
import sys
from pathlib import Path

source = Path("OurDays/Policies/ZoneSearchIndex.swift")
prefs = source.with_name("CalendarDisplayPreferences.swift")
table = Path("OurDays/Resources/ZoneCities.tsv")
strings = table.with_name("ShareCalStrings.swift")
probe = Path(__file__).with_suffix(".swift")


def compile_probe(mode, optimized, scratch):
    # The baseline is compiled from the unmodified production policy files.
    # In the experiment substitute one call only. The same OS, same input,
    # same in-order TSV rows are required. There is no shipping sidecar.
    policy = source
    if mode == "sidecar":
        code = source.read_text(encoding="utf8")
        target = "Self.pinyin(names)"
        assert code.count(target) == 1
        replacement = "Self.offlineReadings(names)"
        code = code.replace(target, replacement)
        code += '''
extension ZoneSearchIndex {
    private static func offlineReadings(_ names: String) -> String {
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        if CommandLine.arguments.contains("--generate") {
            let text = pinyin(names)
            try! text.write(to: url, atomically: true, encoding: .utf8)
            precondition(try! String(contentsOf: url, encoding: .utf8).utf8.elementsEqual(text.utf8))
            return text
        }
        return try! String(contentsOf: url, encoding: .utf8)
    }
}
'''
        policy = scratch / "Experiment.swift"
        policy.write_text(code, encoding="utf8")
    app_language, sep, _ = strings.read_text(encoding="utf8").partition("enum CalendarMode:")
    assert sep and "enum AppLanguage:" in app_language
    language = scratch / "Language.swift"
    language.write_text(app_language, encoding="utf8")
    binary = scratch / (mode + ("-O" if optimized else "-Onone"))
    flags = ["-O", "-whole-module-optimization"] if optimized else ["-Onone"]
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", *flags, language, prefs,
                    policy, probe, "-o", binary], check=True)
    return binary


def validate(report):
    for index, sample in enumerate(report["iterations"]):
        p = sample["pass"]
        assert p["language"] == ["chinese", "chinese", "english", "chinese"][index]
        assert p["zones"] > 100
        for q in p["queries"]:
            ids = q["identifiers"]
            assert len(ids) == len(set(ids))
            if q["text"] in {"北京", "上海", "海口", "杭州", "Shanghai", "shang", "Asia/Shanghai"}:
                assert ids[0] == "Asia/Shanghai"
            elif q["text"] in {"Edinburgh", "London", "伦敦", "愛丁堡", "aidingbao"}:
                assert ids[0] == "Europe/London"
            elif q["text"] == "UTC+8":
                assert "Asia/Shanghai" in ids
            elif q["text"] == "UTC+05:45":
                assert {"Asia/Kathmandu", "Asia/Katmandu"} & set(ids)
            elif q["text"] == "zzzznoresult":
                assert not ids
            elif q["text"] == "":
                assert len(ids) == p["zones"]
    assert len(report["iterations"]) == 4


def signature(report):
    return [[(q["text"], q["identifiers"], q.get("topCity"), q.get("topMatch"))
             for q in item["pass"]["queries"]] for item in report["iterations"]]


def main(scratch):
    scratch.mkdir(parents=True, exist_ok=True)
    sidecar = scratch / "Readings.txt"
    metrics = scratch / "metrics.json"
    result = {
        "platform": platform.platform(),
        "compiler": subprocess.check_output(["xcrun", "swiftc", "--version"], text=True).strip(),
        "sha256": {p.name: hashlib.sha256(p.read_bytes()).hexdigest()
                   for p in (source, prefs, strings, table, probe)},
        "tsvBytes": table.stat().st_size,
        "runs": [],
    }
    binaries = {label: compile_probe(mode, opt, scratch)
                for label, mode, opt in [("debug", "baseline", False),
                                         ("optimized", "baseline", True),
                                         ("experiment", "sidecar", True)]}
    subprocess.run([binaries["experiment"], sidecar, "--generate"], check=True)
    result["sidecarBytes"] = sidecar.stat().st_size
    reference = None
    # Each invocation starts its own process. OS file caches are not flushed.
    for label in ["optimized", "experiment", "debug", "experiment", "optimized", "debug"]:
        report = json.loads(subprocess.check_output([binaries[label], sidecar]))
        result["runs"].append({"mode": label, **report})
        metrics.write_text(json.dumps(result, ensure_ascii=False), encoding="utf8")
        validate(report)
        if reference is None:
            reference = signature(report)
        assert reference == signature(report), label + " search result drift"
        times = [round(p["ready"]["seconds"] - p["begin"]["seconds"], 4)
                 for p in (entry["pass"] for entry in report["iterations"])]
        print(label, "build s [zh, zh, en, zh]", times, flush=True)
    result["sameResults"] = True
    metrics.write_text(json.dumps(result, ensure_ascii=False), encoding="utf8")


if __name__ == "__main__":
    main(Path(sys.argv[1]).resolve())
