#!/usr/bin/env python3
"""Build the offline city index from local GeoNames exports. See zone-cities.md."""
import argparse
import re
import unicodedata
from collections import defaultdict
from pathlib import Path
from zipfile import ZipFile

RESOURCE = Path(__file__).resolve().parents[1] / "OurDays" / "Resources" / "ZoneCities.tsv"
PLACES = {"PPLC", "PPLA", "PPLA2", "PPLA3", "PPLA4", "PPLA5", "PPL", "PPLG", "PPLS"}
CHINESE = ["zh-CN", "zh-Hans", "zh", "zh-SG", "zh-Hant", "zh-TW", "zh-HK", "zh-MO", "zh-MY"]


def read_places(folder):
    places = {}
    with ZipFile(folder / "cities15000.zip") as archive, archive.open("cities15000.txt") as cities:
        for raw in cities:
            fields = raw.decode().rstrip("\r\n").split("\t")
            if fields[7] not in PLACES:
                continue
            key = fields[0]
            if key in places or not fields[2] or not re.fullmatch("[A-Z]{2}", fields[8]) or not fields[17]:
                raise ValueError(f"Invalid or duplicate GeoNames place {key}")
            places[key] = fields
    return places


def read_names(folder, places):
    languages = defaultdict(set)
    names = defaultdict(list)
    ids = {key.encode() for key in places}
    with ZipFile(folder / "alternateNamesV2.zip") as archive, archive.open("alternateNamesV2.txt") as source:
        for raw in source:
            if raw.split(b"\t", 2)[1] not in ids:
                continue
            # Exclude colloquial, historical and expired names.
            _, key, lang, name, preferred, _, informal, historic, _, until = raw.decode().rstrip("\r\n").split("\t")
            if informal or historic or until:
                continue
            if re.fullmatch("[a-z]{2}", lang):
                languages[key].add(lang)
            if lang == "en" or (lang in CHINESE and re.search("[一-鿿]", name)):
                name = " ".join(name.split())
                if name:
                    names[key].append((lang, name, preferred))
    return languages, names


def city_row(place, names):
    english = []
    chinese = []
    for lang, name, preferred in names:
        if lang == "en":
            english.append((not preferred, len(name), name))
        elif len(name) > 1:
            chinese.append((CHINESE.index(lang), not preferred, len(name), name))

    # Retain the Latin fallback even where it differs from the English name.
    latin = [item[-1] for item in sorted(english)] + [place[2]]
    han = [item[-1] for item in sorted(chinese)]
    # Prefer the shorter name when both the city and its municipal form
    # are attested. A short nickname alone need not be the city's name.
    label = next((name for name in han if name + "市" in han or name + "特别市" in han),
                 han[0] if han else "")
    extra = list(dict.fromkeys(latin + han))
    if any("|" in name for name in extra):
        raise ValueError(f"Unexpected delimiter in place {place[0]}")
    aliases = [name for name in extra if name not in (latin[0], label)]
    return place[17], place[8], place[10], latin[0], label, "|".join(aliases) or "-"


def disambiguate(folder, rows):
    # A name can refer to different time zones even within one country.
    by_name = defaultdict(list)
    for row in rows:
        for name in [row[3], row[4], *row[5].split("|")]:
            folded = unicodedata.normalize("NFKD", name.casefold())
            key = "".join(char for char in folded if char.isalnum())
            if key:
                by_name[row[1], key].append(row)
    ambiguous = set()
    for matches in by_name.values():
        if len({row[0] for row in matches}) > 1:
            ambiguous.update(matches)

    regions = {}
    for line in (folder / "admin1CodesASCII.txt").read_text(encoding="utf-8").splitlines():
        code, name, _, _ = line.split("\t")
        regions[code] = name
    for row in rows:
        region = regions[f"{row[1]}.{row[2]}"] if row in ambiguous else ""
        yield (*row[:2], region, *row[3:])


def build(folder):
    places = read_places(folder)
    languages, names = read_names(folder, places)
    candidates = []
    zones = set()
    # Prioritize capitals and larger cities. Language count also captures
    # internationally recognized smaller towns. Keep one place per zone.
    for key, place in sorted(places.items(), key=lambda item: (
            item[1][7] != "PPLC", -int(item[1][14]), int(item[0]))):
        if (place[17] not in zones or place[7] in {"PPLC", "PPLA"}
                or int(place[14]) >= 250_000 or len(languages[key]) >= 10):
            candidates.append(city_row(place, names[key]))
            zones.add(place[17])
    rows = dict.fromkeys(disambiguate(folder, candidates))
    if not rows:
        raise ValueError("No eligible cities")
    print(f"{len(rows)} rows, {len({row[1] for row in rows})} regions, "
          f"{len(zones)} zones, {sum(bool(row[4]) for row in rows)} Chinese names, "
          f"{sum(bool(row[2]) for row in rows)} disambiguated rows")
    return "".join("\t".join(row) + "\n" for row in rows).encode()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path, help="Folder with the three GeoNames files listed in zone-cities.md")
    parser.add_argument("--check", action="store_true", help="Compare without writing")
    args = parser.parse_args()
    data = build(args.folder)
    if args.check:
        if RESOURCE.read_bytes().replace(b"\r\n", b"\n") != data:
            raise SystemExit("ZoneCities.tsv does not match the supplied exports")
    else:
        RESOURCE.write_bytes(data)
