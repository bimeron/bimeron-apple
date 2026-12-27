#!/usr/bin/env python3
"""Check source localization tables without building or running Bimeron."""

import collections
import pathlib
import plistlib
import re
import subprocess
import sys

SOURCE = pathlib.Path(__file__).resolve().parents[1] / "Sources/BimeronApp"
DIRECT_KEY = re.compile(r'\b(?:t|translate)\("([^"\\\n]+)"\s*\)')
FORMAT = re.compile(r'%%|%(?:(\d+)\$)?([-+#0 ]*\d*(?:\.\d+)?)(hh|ll|[hljztL])?([@diouxXfFeEgGaAcsp])')


def table(language):
    path = SOURCE / "Resources" / f"{language}.lproj" / "Localizable.strings"
    return plistlib.loads(subprocess.check_output(["plutil", "-convert", "xml1", "-o", "-", str(path)]))


def arguments(value):
    implicit = 0
    tokens = collections.Counter()
    for match in FORMAT.finditer(value):
        if match[0] == "%%":
            continue
        position, _, length, specifier = match.groups()
        if position is None:
            implicit += 1
        tokens[int(position) if position else implicit, length, specifier] += 1
    return tokens


def main():
    en, ru = table("en"), table("ru")
    errors = [f"Unpaired key: {key}" for key in sorted(en.keys() ^ ru.keys())]
    for key in sorted(en.keys() & ru.keys()):
        if not en[key].strip() or not ru[key].strip():
            errors.append(f"Empty translation: {key}")
        if arguments(key) != arguments(en[key]) or arguments(key) != arguments(ru[key]):
            errors.append(f"Format arguments differ: {key}")
    for path in sorted(SOURCE.rglob("*.swift")):
        for line, source in enumerate(path.read_text().splitlines(), 1):
            for key in DIRECT_KEY.findall(source):
                if key not in en or key not in ru:
                    errors.append(f"{path.relative_to(SOURCE)}:{line}: missing key {key}")
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    print(f"Checked {len(en)} paired EN/RU keys, format arguments and direct source lookup keys.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
