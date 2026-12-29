#!/usr/bin/env python3
"""Extract the children of the "parsed" map from ground-truth annotation files.

For every ``*.json.gt`` file in the target directory (default: ``gt/`` next to
this script), keep only the contents of ``result.parsed`` and write them to a
sibling file with the same name plus a ``2`` suffix
(e.g. ``IMG_8560.JPG.json.gt`` -> ``IMG_8560.JPG.json.gt2``).
"""

import json
import sys
from pathlib import Path


def process_dir(src_dir: Path) -> None:
    files = sorted(src_dir.glob("*.json.gt"))
    if not files:
        print(f"No *.json.gt files found in {src_dir}", file=sys.stderr)
        return

    for path in files:
        with path.open(encoding="utf-8") as fh:
            data = json.load(fh)

        parsed = data.get("result", {}).get("parsed")
        if parsed is None:
            print(f"WARNING: no result.parsed in {path.name}", file=sys.stderr)
            continue

        out_path = path.with_name(path.name + "2")
        with out_path.open("w", encoding="utf-8") as fh:
            json.dump(parsed, fh, indent=2, ensure_ascii=False)
            fh.write("\n")

    print(f"Processed {len(files)} file(s) in {src_dir}")


def main() -> None:
    if len(sys.argv) > 1:
        src_dir = Path(sys.argv[1])
    else:
        src_dir = Path(__file__).resolve().parent / "gt"
    process_dir(src_dir)


if __name__ == "__main__":
    main()
