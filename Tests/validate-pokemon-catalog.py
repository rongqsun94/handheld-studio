"""Verify the 39-title catalog and optionally audit the pinned text metadata."""

import argparse
import hashlib
import json
import re
from collections import Counter
from pathlib import Path
from urllib.request import urlopen


PROJECT = Path(__file__).resolve().parents[1]
EXPECTED_PLATFORMS = {"gb": 4, "gbc": 3, "gba": 5, "nds": 9, "3ds": 8, "switch": 10}
EXPECTED_GENERATIONS = {1: 4, 2: 3, 3: 5, 4: 5, 5: 4, 6: 4, 7: 6, 8: 5, 9: 3}
EXPECTED_KINDS = {
    "gb": {"sha1"},
    "gbc": {"sha1"},
    "gba": {"sha1", "cartCode"},
    "nds": {"sha1", "cartCode"},
    "3ds": {"sha1", "titleId"},
    "switch": {"titleId"},
}
DAT_REGION_CODES = {
    "Australia": "AU", "Europe": "EU", "France": "FR", "Germany": "DE",
    "Italy": "IT", "Japan": "JP", "Korea": "KR", "Spain": "ES",
    "Taiwan": "TW", "USA": "US",
}
EXCLUDED_DAT_TAG = re.compile(
    r"\((?:Unl|Pirate|Debug(?: Version)?|Proto|Kiosk|Pokemon Box|Switch|Wii U Virtual Console|Video|Save Data)\)"
)
PINNED_GITHUB_URL = re.compile(r"https://github\.com/([^/]+/[^/]+)/blob/([0-9a-f]{40})/(.+)")


def source_for(platform, kind):
    if kind != "titleId":
        return f"no-intro-{platform}"
    return "azahar" if platform == "3ds" else "titledb-jp"


def validate_structure(catalog):
    assert catalog["schemaVersion"] == 1
    titles = catalog["titles"]
    assert Counter(title["platform"] for title in titles) == EXPECTED_PLATFORMS
    assert Counter(title["generation"] for title in titles) == EXPECTED_GENERATIONS
    assert len({title["id"] for title in titles}) == len(titles)

    table = re.findall(
        r"^\| (\d+) \| ([^|]+) \| (GB|GBC|GBA|DS|3DS|Switch) \|",
        (PROJECT / "Compatibility.md").read_text(encoding="utf-8"), re.M,
    )
    platform_names = {"DS": "nds"}
    expected_titles = [
        (int(generation), name.strip(), platform_names.get(platform, platform.lower()))
        for generation, name, platform in table
    ]
    assert [
        (title["generation"], title["name"], title["platform"]) for title in titles
    ] == expected_titles, "Catalog and compatibility checklist differ"

    sources = {source["id"]: source for source in catalog["sources"]}
    assert len(sources) == len(catalog["sources"])
    assert set(sources) == {
        source_for(platform, kind)
        for platform, kinds in EXPECTED_KINDS.items()
        for kind in kinds
    }
    for source in sources.values():
        assert source["name"]
        assert PINNED_GITHUB_URL.fullmatch(source["url"]), source
        assert re.fullmatch(r"[0-9a-f]{64}", source["sha256"]), source

    seen = set()
    all_regions = set(DAT_REGION_CODES.values())
    for title in titles:
        platform = title["platform"]
        assert re.fullmatch(r"[a-z0-9]+(?:-[a-z0-9]+)*", title["id"]), title["id"]
        counts = Counter(identifier["kind"] for identifier in title["identifiers"])
        assert set(counts) == EXPECTED_KINDS[platform], title["id"]
        if "titleId" in counts:
            assert counts["titleId"] == 1, title["id"]
        if "sha1" in counts:
            assert any(
                "JP" in identifier["region"].split("/")
                for identifier in title["identifiers"] if identifier["kind"] == "sha1"
            ), title["id"]

        for identifier in title["identifiers"]:
            kind = identifier["kind"]
            value = identifier["value"]
            records = identifier["records"]
            regions = identifier["region"].split("/")
            assert identifier["source"] == source_for(platform, kind), identifier
            assert records and len(set(records)) == len(records), identifier
            assert all(isinstance(record, str) and record for record in records), identifier
            assert len(regions) == len(set(regions)), identifier
            key = (kind, value)
            assert key not in seen, f"Duplicate identifier {key}"
            seen.add(key)
            if kind == "titleId":
                pattern = r"00040000[0-9A-F]{6}00" if platform == "3ds" else r"0100[0-9A-F]{9}000"
                assert re.fullmatch(pattern, value), identifier
                assert regions == ["ANY"] and len(records) == 1, identifier
                if platform == "switch":
                    assert re.fullmatch(r"7001[0-9]{10}", identifier["nsuId"]), identifier
            else:
                pattern = r"[0-9A-F]{40}" if kind == "sha1" else r"[0-9A-Z]{4}"
                assert re.fullmatch(pattern, value), identifier
                assert set(regions) <= all_regions, identifier
                assert not any(EXCLUDED_DAT_TAG.search(record) for record in records), identifier
                if kind == "sha1":
                    assert len(records) == 1, identifier

    green = next(title for title in titles if title["id"] == "green")
    assert all(identifier["region"] == "JP" for identifier in green["identifiers"])
    return len(seen)


def read_pinned_source(source):
    repo, commit, path = PINNED_GITHUB_URL.fullmatch(source["url"]).groups()
    raw_url = f"https://raw.githubusercontent.com/{repo}/{commit}/{path}"
    with urlopen(raw_url, timeout=60) as response:
        contents = response.read()
    assert hashlib.sha256(contents).hexdigest() == source["sha256"], source["id"]
    return contents.decode("utf-8")


def dat_records(text):
    for entry in re.findall(r"^game \(\n(.*?)^\)", text, re.M | re.S):
        name = re.match(r'\s*name "([^"]+)"', entry)
        if name:
            yield name[1], entry


def verify_upstream(catalog):
    for source in catalog["sources"]:
        source_id = source["id"]
        text = read_pinned_source(source)
        if source_id.startswith("no-intro-"):
            records = dict(dat_records(text))
        elif source_id == "azahar":
            records = {record["directory"]: record for record in json.loads(text)}
        else:
            records = json.loads(text)
        for title in catalog["titles"]:
            for identifier in title["identifiers"]:
                if identifier["source"] == source_id:
                    verify_identifier(title, identifier, records)


def verify_identifier(title, identifier, records):
    kind, value = identifier["kind"], identifier["value"]
    record_names = identifier["records"]
    if kind == "titleId":
        if title["platform"] == "3ds":
            game = records[f"pokemon-{title['id']}"]
            assert [game["title"]] == record_names, identifier
            assert value in {release["id"] for release in game["releases"]}, identifier
        else:
            game = records[identifier["nsuId"]]
            assert game["id"] == value and game["isDemo"] is False, identifier
            assert [game["name"]] == record_names, identifier
            assert "Nintendo Switch 2 Edition" not in game["name"], identifier
        return

    region_codes = set()
    for name in record_names:
        entry = records[name]
        regions = re.search(r'^\s*region "([^"]+)"', entry, re.M)[1]
        region_codes.update(DAT_REGION_CODES[region] for region in regions.split(" / "))
        signature = f"sha1 {value}" if kind == "sha1" else f'serial "{value}"'
        rom_lines = re.findall(r"^\s*rom \( (.+) \)$", entry, re.M)
        assert any(
            signature in line and not EXCLUDED_DAT_TAG.search(line) for line in rom_lines
        ), identifier
    assert region_codes == set(identifier["region"].split("/")), identifier


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--verify-upstream", action="store_true", help="recheck pinned public metadata")
    args = parser.parse_args()
    catalog = json.loads((PROJECT / "Resources" / "PokemonCatalog.json").read_text(encoding="utf-8"))
    total = validate_structure(catalog)
    if args.verify_upstream:
        verify_upstream(catalog)
    print(f"Validated {len(catalog['titles'])} titles and {total} unique identifiers")


if __name__ == "__main__":
    main()
