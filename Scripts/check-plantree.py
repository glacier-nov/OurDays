#!/usr/bin/env python3
"""Checks docs/plantree and the places that cite it. Run from anywhere:

    python3 Scripts/check-plantree.py

It fails when:
  - two decisions in one topic share a number, or a file's number and its title differ;
  - a relative link or image in docs/plantree points at a file that isn't there;
  - a topic folder is missing from the table in docs/plantree/README.md, or the reverse;
  - a code comment cites a decision without its topic, or one that doesn't exist.

The rules themselves are in docs/plantree/README.md. Standard library only.
"""
import re
import sys
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PLANTREE = ROOT / "docs" / "plantree"
PLANS = PLANTREE / "plans"
# Where code cites decisions. Markdown is left out: prose there links to the file instead.
CODE_DIRS = ["OurDays", "OurDaysTests", "OurDaysUITests", "Scripts"]
CODE_SUFFIXES = {".swift", ".sh"}

FILE_NAME = re.compile(r"^(\d{4})-[a-z0-9-]+\.md$")
TITLE = re.compile(r"^# Decision (\d{4})\b")
LINK = re.compile(r"\]\(([^)\s]+)\)")
CODE_SPAN = re.compile(r"`[^`\n]*`")
# A comment that wraps between the topic and "decision" still reads as one citation.
COMMENT_WRAP = re.compile(r"\n[ \t]*(?:///?|#)[ \t]*")
CITATION = re.compile(r"(?:([A-Za-z][A-Za-z-]*)[`/]?\s+)?[Dd]ecisions?\s+(\d{4})")


def rel(path):
    return path.relative_to(ROOT).as_posix()


def check_decisions(errors):
    """Returns {topic: {number}} for the decisions on disk."""
    known = {}
    for topic_dir in sorted(p for p in PLANS.iterdir() if p.is_dir()):
        by_number = defaultdict(list)
        for path in sorted((topic_dir / "decisions").glob("*")):
            match = FILE_NAME.match(path.name)
            if not match:
                errors.append(f"{rel(path)}: name should look like NNNN-some-slug.md")
                continue
            number = match.group(1)
            by_number[number].append(path)
            first_line = path.read_text(encoding="utf-8").split("\n", 1)[0]
            title = TITLE.match(first_line)
            if not title:
                errors.append(f"{rel(path)}: first line should start with '# Decision {number}'")
            elif title.group(1) != number:
                errors.append(
                    f"{rel(path)}: the file is numbered {number} but its title says {title.group(1)}"
                )
        for number, paths in sorted(by_number.items()):
            if len(paths) > 1:
                names = ", ".join(p.name for p in paths)
                errors.append(
                    f"{rel(topic_dir)}: number {number} is used twice ({names}); "
                    "renumber the newer one, with its title and the places that cite it"
                )
        known[topic_dir.name] = set(by_number)
    return known


def check_links(errors):
    for path in sorted(PLANTREE.rglob("*.md")):
        text = CODE_SPAN.sub("", path.read_text(encoding="utf-8"))
        for target in LINK.findall(text):
            if re.match(r"[a-z][a-z0-9+.-]*:", target) or target.startswith("#"):
                continue
            file_part = target.split("#", 1)[0]
            if file_part and not (path.parent / file_part).exists():
                errors.append(f"{rel(path)}: link to '{target}' points at nothing")


def check_topic_table(known, errors):
    readme = (PLANTREE / "README.md").read_text(encoding="utf-8")
    listed = set(re.findall(r"\]\(plans/([a-z0-9-]+)/decisions/\)", readme))
    for topic in sorted(set(known) - listed):
        errors.append(f"docs/plantree/README.md: topic '{topic}' is missing from the topic table")
    for topic in sorted(listed - set(known)):
        errors.append(f"docs/plantree/README.md: the topic table lists '{topic}', which has no folder")


def check_citations(known, errors):
    for directory in CODE_DIRS:
        for path in sorted((ROOT / directory).rglob("*")):
            if path.suffix not in CODE_SUFFIXES or not path.is_file():
                continue
            text = COMMENT_WRAP.sub(" ", path.read_text(encoding="utf-8", errors="replace"))
            for topic, number in CITATION.findall(text):
                if topic not in known:
                    errors.append(
                        f"{rel(path)}: 'decision {number}' needs its topic in front, "
                        f"like 'notifications decision {number}' (every topic starts at 0001)"
                    )
                elif number not in known[topic]:
                    errors.append(f"{rel(path)}: there is no {topic} decision {number}")


def main():
    errors = []
    known = check_decisions(errors)
    check_links(errors)
    check_topic_table(known, errors)
    check_citations(known, errors)
    for error in errors:
        print(f"error: {error}")
    total = sum(len(numbers) for numbers in known.values())
    if errors:
        print(f"\n{len(errors)} problem(s) in docs/plantree. The rules are in docs/plantree/README.md.")
        return 1
    print(f"docs/plantree is consistent: {total} decisions in {len(known)} topics.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
