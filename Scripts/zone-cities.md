# Updating the time zone search index

The app ships `OurDays/Resources/ZoneCities.tsv` with its [GeoNames attribution](../OurDays/Resources/ZoneCities-LICENSE.txt). The adapted data is licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The picker works offline. Normal builds need neither Python nor the source exports.

## Regenerate

Download [cities15000.zip](https://download.geonames.org/export/dump/cities15000.zip), [alternateNamesV2.zip](https://download.geonames.org/export/dump/alternateNamesV2.zip) and [admin1CodesASCII.txt](https://download.geonames.org/export/dump/admin1CodesASCII.txt) from the same daily [GeoNames export](https://download.geonames.org/export/dump/readme.txt). Keep the three files outside the repository. With Python 3.9+ and its standard library, run from the repository root:

```sh
python3 Scripts/build-zone-cities.py /path/to/exports
python3 Scripts/build-zone-cities.py /path/to/exports --check
```

The second command rebuilds in memory and checks the tracked file, ignoring CRLF conversion. To reproduce a previous version, use the same exports. GeoNames updates the live links in place. Check the diff and counts, test names such as Haikou, Edinburgh and Cambridge, and update the attribution date and input hashes on refresh.

| 2026-12-28 export | SHA-256 |
| --- | --- |
| cities15000.zip | `6c43e3d549b3a91ade2b244a915c6c5d8bd86dff05a5479811ec40e480b7544e` |
| alternateNamesV2.zip | `8550676c45082599b4988e0c62ee19ed4194a611d470822d7b3bd911016e89af` |
| admin1CodesASCII.txt | `f8f097f17c62ce2d751a235be3cae5ca5d099c5794d8eab3afb0385f08f05813` |

## Selection and format

The generator joins current populated places to alternate names by GeoNames ID. It includes national and first-level administrative capitals, cities of at least 250,000 people, and places with names in at least ten two-letter language codes. This last rule helps smaller towns with international recognition but depends on translation coverage. For each time zone in the filtered source, keep the first place even if none meets these thresholds. National capitals (PPLC) come first, then places in descending population order, with the lowest GeoNames ID breaking ties.

Each UTF-8 line contains six tab-separated fields with no header:

1. IANA time zone identifier from GeoNames.
2. Country or territory code.
3. First-level region name only when a city name or alias matches multiple time zones in the same country. For example, San Pedro in Argentina can refer to Buenos Aires or Misiones.
4. English name or Latin fallback.
5. Chinese name when available, sometimes only in traditional characters.
6. Other names separated by `|`, or `-` if absent.

The generator uses case-folded letters and digits after Unicode NFKD normalization to find ambiguous names. It removes exact duplicate rows after adding region names. It omits alternate names marked colloquial, historical or expired. The index is a search aid with partial geographic and language coverage. At runtime, the picker normalizes traditional Chinese characters, derives pinyin from the primary Chinese names, and calculates each system time zone’s offset at the same current instant.
