"""Generate conservative evidence coverage for the 239-state RU/EN gallery."""

import argparse
import csv
import re
from collections import Counter, defaultdict
from pathlib import Path


def table(path):
    with path.open(newline="") as stream:
        return list(csv.reader(stream, delimiter="\t"))


def gallery_index(path):
    with path.open(newline="") as stream:
        rows = list(csv.DictReader(stream, delimiter="\t"))
    index = {(int(row["gallery_number"]), row["language"]): row for row in rows}
    keys = {(number, language) for number in range(1, 240) for language in ("ru", "en")}
    if len(rows) != len(keys) or index.keys() != keys:
        raise ValueError("Gallery must contain exactly states 1–239 once in each language")
    for number, language in keys:
        row = index[number, language]
        if row["id"] != index[number, "en"]["id"]:
            raise ValueError(f"Gallery ID mismatch for state {number}")
        if not (path.parent / row["file"]).is_file():
            raise FileNotFoundError(row["file"])
    return index


def hosted_candidates(path, index):
    with path.open(newline="") as stream:
        rows = list(csv.DictReader(stream, delimiter="\t"))
    by_id = {row["id"]: number for (number, language), row in index.items() if language == "en"}
    for row in rows:
        rel = Path(row["path"])
        stem = rel.stem
        # These render functions select the application language explicitly.
        if match := re.fullmatch(r"a12-light-(en|ru)-(settings|auto|unavailable|running)", stem):
            language, state = match.groups()
            yield {"settings": 192, "auto": 195, "unavailable": 196, "running": 198}[state], language, rel
        elif match := re.fullmatch(r"a14-light-(209-recovery-unavailable|210-timeout|211-completed-without-verdict)(-ru)?", stem):
            yield int(match[1][:3]), "ru" if match[2] else "en", rel
        elif stem.removesuffix("-ru") in {
            "a06-light-edit", "a06-light-clone-editor", "a06-light-no-usable",
            "a05-light-plugin-obfs-local-revealed", "a05-light-plugin-v2ray-plugin-revealed",
        }:
            yield {
                "a06-light-edit": 34, "a06-light-clone-editor": 35, "a06-light-no-usable": 28,
                "a05-light-plugin-obfs-local-revealed": 70, "a05-light-plugin-v2ray-plugin-revealed": 71,
            }[stem.removesuffix("-ru")], "ru" if stem.endswith("-ru") else "en", rel
        elif match := re.fullmatch(r"a13-light-ping-component-(9|10|11)(-ru)?", stem):
            yield int(match[1]), "ru" if match[2] else "en", rel
        elif stem in ("a02-menu-state-connected", "a02-menu-state-stopping", "a02-menu-state-failed"):
            yield {"a02-menu-state-connected": 223, "a02-menu-state-stopping": 228,
                   "a02-menu-state-failed": 230}[stem], "ru", rel
        elif match := re.fullmatch(r"a02-profiles-([2-7])(-en)?", stem):
            yield int(match[1]), "en" if match[2] else "ru", rel
        elif stem.startswith("a05-") and (match := re.fullmatch(r"a05-light-(75|115|116)-[a-z-]+", stem)):
            yield int(match[1]), "ru" if stem.endswith("-ru") else "en", rel
        elif match := re.fullmatch(r"a01-light-(237|238)-quit-(en|ru)", stem):
            yield int(match[1]), match[2], rel
        elif match := re.fullmatch(r"a12-(\d{2,3})-(en|ru)-([a-z0-9.-]+)", stem):
            number = int(match[1])
            if number == 119:
                if match[3] == "bimeron-raw":
                    yield number, match[2], rel
            elif number in {65, 117, 118, 120, 121, 122, 124, 125, 127, 129, 130, 131, 132, 172, 197}:
                yield number, match[2], rel
        elif match := re.fullmatch(r"(settings|wireguard)-(en|ru)-[0-9]+x[0-9]+", stem):
            yield 192 if match[1] == "settings" else 123, match[2], rel
        elif match := re.fullmatch(r"a15-light-about(?:-(ru|en))?(?:-minimum)?", stem):
            yield 203, match[1] or "en", rel
        elif match := re.fullmatch(r"a(01|03|07|09|10|11|13|14)-light-(\d{1,3})(?:-[a-z][a-z-]+)?", stem):
            owner, number = int(match[1]), int(match[2])
            ranges = {1: range(1, 9), 3: range(12, 28), 7: range(36, 51), 9: range(137, 155),
                      10: range(155, 172), 11: range(158, 192), 13: range(201, 217), 14: (205, 206, 207, 208, 212, 215, 217)}
            # A01's ImageRenderer misses the real List for populated states.
            if number in ranges[owner] and (owner != 1 or number in (1, 8)):
                default = "ru" if owner in (1, 3) or (owner, number) == (9, 138) else "en"
                language = stem[-2:] if stem.endswith(("-en", "-ru")) else default
                yield number, language, rel
        elif stem.startswith("a04-"):
            language = "ru" if stem.endswith("-ru") else "en"
            fixture_id = stem.removeprefix("a04-").removesuffix("-ru")
            fixture_id = {"light-vless-tcp-tls": "light-vless-tls", "light-vless-tcp-reality": "light-tcp-reality",
                          "light-vless-ws-tls": "light-ws", "light-vless-ws-reality": "light-ws-reality",
                          "light-vless-grpc-tls": "light-grpc", "light-vless-grpc-reality": "light-grpc-reality",
                          "light-vless-xhttp-tls": "light-xhttp", "light-vless-xhttp-reality": "light-xhttp-reality",
                          "edit-profile": "light-edit-profile", "fixture-file-imported": "fixture-file",
                          "fixture-ssh-imported": "fixture-ssh"}.get(fixture_id, fixture_id)
            if fixture_id in by_id:
                yield by_id[fixture_id], language, rel
        elif match := re.fullmatch(r"a08-light-(empty-form|raw|plain|key-invalid|allowed-empty|allowed-invalid|reserved|1\.0|1\.5|2\.0|3\.1|long-allowed)", stem):
            number = {"empty-form": 117, "raw": 118, "plain": 120, "key-invalid": 121,
                      "allowed-empty": 122, "allowed-invalid": 123, "reserved": 124,
                      "1.0": 129, "1.5": 130, "2.0": 131, "3.1": 132, "long-allowed": 172}[match[1]]
            yield number, "en", rel


def collect(index, hosted, ui15, ui39, ui39_language):
    evidence = defaultdict(list)

    def add(key, status, frame):
        if not frame.is_file():
            raise FileNotFoundError(frame)
        item = status, frame
        if item not in evidence[key]:
            evidence[key].append(item)

    for number, language, frame in hosted_candidates(hosted, index):
        add((number, language), "hosted-related", hosted.parent / frame)

    by_ref = {row["file"]: key for key, row in index.items()}
    for manifest in ui15:
        for frame, _, reference, method in table(manifest):
            if reference and reference in by_ref and method == "GUI":
                add(by_ref[reference], "historical-window", manifest.parent / frame)

    for frame, _, reference, method in table(ui39):
        if reference and method == "GUI":
            # 46 and 51 show the mixed source scenario at two sizes.
            if not reference.isdecimal() or not 46 <= int(reference) <= 50:
                raise ValueError(f"Unknown final UI39 gallery reference: {reference!r}")
            add((int(reference), ui39_language), "baseline-window", ui39.parent / frame)
    return evidence


def gap_class(number, other_language):
    if number in {9, 10, 11, 75, 115, 116, 204, 206, 207, 208, 214, 215, 217,
                  218, 219, 220, 234, 236, 237, 238, 239}:
        return "runtime-or-fixture-only"
    if number in {21, 29, 30, 31, 66, 67, 68, 69, 105, 106, 107, 108, 109, 114, 126,
                  133, 134, 135, 136, 145, 146, 147, 151, 193, 194, 199, 200,
                  *range(221, 234), 235}:
        return "native-interaction-evidence"
    if other_language:
        return "other-language-evidence-only"
    return "no-mapped-frame-in-either-language"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gallery", type=Path, required=True)
    parser.add_argument("--hosted", type=Path, required=True)
    parser.add_argument("--ui15", type=Path, action="append", default=[])
    parser.add_argument("--ui39", type=Path, required=True)
    parser.add_argument("--ui39-language", choices=("ru", "en"), required=True,
                        help="Observed language of the final WindowServer frames")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    index = gallery_index(args.gallery)
    evidence = collect(index, args.hosted, args.ui15, args.ui39, args.ui39_language)
    counts = Counter()
    with args.output.open("x", newline="") as stream:
        writer = csv.writer(stream, delimiter="\t", lineterminator="\n")
        writer.writerow(["number", "id", "language", "reference", "strongest_evidence", "gap", "frames"])
        for (number, language), row in sorted(index.items()):
            items = evidence[number, language]
            if any(kind == "baseline-window" for kind, _ in items):
                state = "baseline-window"
            elif any(kind == "hosted-related" for kind, _ in items):
                state = "hosted-related"
            elif items:
                state = "historical-window"
            else:
                state = "no-mapped-evidence"
            counts[language, state] += 1
            other_language = "en" if language == "ru" else "ru"
            gap = gap_class(number, evidence.get((number, other_language))) if not items else ""
            writer.writerow([number, row["id"], language, row["file"], state, gap,
                             "; ".join(f"{kind}: {path}" for kind, path in items)])
    for (language, state), count in sorted(counts.items()):
        print(f"{language}\t{state}\t{count}")


if __name__ == "__main__":
    main()
