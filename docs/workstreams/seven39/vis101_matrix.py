"""Join the VIS101 audit scope to explicitly reviewed action and image evidence."""

import argparse
import csv
from pathlib import Path


OWNERS = {
    "A02": {29, 30},
    "A03": {21},
    "A04": {66, 67, 68, 69, 96, 105, 106, 107, 108, 109, 114},
    "A09": {142, 145, 146, 147, 151},
    "A12": {125, 126, 127, 128, 133, 134, 135, 136, 193, 194, 197, 199},
    "A13": {*range(221, 234), 235},
    "A14": {204, 214, 218, 219, 220, 234, 236, 239},
}

CRITERIA = {
    21: "HTTPS purpose picker open and selection dispatched",
    29: "Beacon removal prompt visible; Cancel preserves the target",
    30: "Atlas removal prompt visible; confirm removes only the target",
    66: "Protocol menu open at the first entries",
    67: "Protocol menu open at the last entries",
    68: "Cipher menu open and choice dispatched",
    69: "Plugin menu open and choice dispatched",
    96: "Local SOCKS5 general editor presented in a dark host",
    105: "VLESS Flow menu open and choice dispatched",
    106: "VLESS fingerprint menu open and choice dispatched",
    107: "VLESS transport menu open and choice dispatched",
    108: "VLESS security menu open and unavailable options shown",
    109: "VLESS XHTTP preset menu open and choice dispatched",
    114: "Dirty-editor discard confirmation shown and an action selected",
    125: "AmneziaWG disclosure visible with version control",
    126: "AmneziaWG version picker open",
    127: "Plain WireGuard selected and confirmation state visible",
    128: "Key-generation refusal shown from the request handler",
    133: "Bottom of the AmneziaWG form reached by scrolling",
    134: "Additional AmneziaWG fields reached by scrolling",
    135: "Version downgrade confirmation shown",
    136: "Remove AmneziaWG confirmation shown",
    142: "Local SOCKS5 mode switch and reference IPv6 confirmation",
    145: "DNS mode picker open",
    146: "DNS server context menu open",
    147: "DNS server visibly selected following an action",
    151: "DoH preset picker open",
    193: "Theme picker open",
    194: "Language picker open",
    197: "Auto-connect profile picker open",
    199: "Theme restart confirmation shown",
    231: "Failed tooltip visibly presented by the status item",
    232: "Connected tooltip visibly presented by the status item",
    233: "Disconnected tooltip visibly presented by the status item",
}

EVIDENCE_COLUMNS = ("action_status", "action_evidence", "image_status", "inspected_png", "reference_delta", "source")


def rows(path):
    with path.open(newline="") as stream:
        return list(csv.DictReader(stream, delimiter="\t"))


def key(row):
    return int(row["number"]), row["language"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("gaps", type=Path)
    parser.add_argument("gallery", type=Path)
    parser.add_argument("evidence", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    scope = rows(args.gaps)
    if len(scope) != 101 or len({key(row) for row in scope}) != 101:
        raise ValueError("VIS101 scope must contain 101 distinct state and language pairs")
    gallery = {key({"number": row["gallery_number"], "language": row["language"]}): row
               for row in rows(args.gallery)}
    for language in ("en", "ru"):
        entry = gallery[96, language]
        scope.append({"number": "96", "language": language, "id": entry["id"],
                      "reference": entry["file"], "gap": "separate-dark-host-review"})
    review_rows = rows(args.evidence)
    evidence = {key(row): row for row in review_rows}
    if len(evidence) != len(review_rows) or evidence.keys() - {key(row) for row in scope}:
        raise ValueError("Duplicate or out-of-scope review")
    for row in review_rows:
        if row["image_status"] in {"observed", "partial"} and not row["inspected_png"]:
            raise ValueError(f"{key(row)} has no inspected path")
        if row["image_status"] != "unverified" and row["inspected_png"] and not Path(row["inspected_png"]).is_file():
            raise FileNotFoundError(row["inspected_png"])

    with args.output.open("x", newline="") as stream:
        writer = csv.writer(stream, delimiter="\t", lineterminator="\n")
        writer.writerow(("number", "language", "id", "reference", "original_gap", "owner", "criterion", *EVIDENCE_COLUMNS))
        for row in sorted(scope, key=key):
            number, language = key(row)
            owner = next((name for name, numbers in OWNERS.items() if number in numbers), "")
            criterion = CRITERIA.get(number, row["id"])
            facts = evidence.get((number, language), {})
            writer.writerow((number, language, row["id"], row["reference"], row["gap"], owner, criterion,
                             *(facts.get(column, "unverified" if column.endswith("_status") else "")
                               for column in EVIDENCE_COLUMNS)))


if __name__ == "__main__":
    main()
