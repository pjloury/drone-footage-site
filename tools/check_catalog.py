#!/usr/bin/env python3
"""Validate catalog.json before it ships to R2 (run by tools/upload_catalog.sh).

Catches the bug that put "Ka\\u02bbanapali" on screen: a caption holding a
literal backslash escape (double-escaped JSON) instead of the real character.

Usage: python3 tools/check_catalog.py [path/to/catalog.json]   (exit 1 on problems)
"""
import json, re, sys, unicodedata

ESCAPE = re.compile(r"\\(u[0-9a-fA-F]{4}|u\{[0-9a-fA-F]+\}|x[0-9a-fA-F]{2}|[nrt\"\\/])")
CATEGORIES = {"coastal", "cities", "mountains", "desert", "forest", "lakes", "rivers"}


def problems(catalog):
    out = []
    videos = catalog.get("videos") if isinstance(catalog, dict) else None
    if not isinstance(videos, list) or not videos:
        return ["top level must be an object with a non-empty 'videos' list"]
    seen = set()
    for i, v in enumerate(videos):
        where = f"videos[{i}] (id {v.get('id')!r})"
        vid = v.get("id")
        if not isinstance(vid, int):
            out.append(f"{where}: 'id' must be an integer")
        elif vid in seen:
            out.append(f"{where}: duplicate id")
        seen.add(vid)
        cap = v.get("caption")
        if not isinstance(cap, str) or not cap.strip():
            out.append(f"{where}: missing caption")
            continue
        if "\\" in cap:
            m = ESCAPE.search(cap)
            hint = f" — literal escape '{m.group(0)}', write the real character instead" if m else ""
            out.append(f"{where}: caption {cap!r} contains a backslash{hint}")
        if any(unicodedata.category(c) in ("Cc", "Cf") and c != "\u200d" for c in cap):
            out.append(f"{where}: caption {cap!r} contains control/invisible characters")
        if cap != cap.strip():
            out.append(f"{where}: caption has leading/trailing whitespace")
        if unicodedata.normalize("NFC", cap) != cap:
            out.append(f"{where}: caption is not NFC-normalized")
        for key in ("lat", "lng"):
            if key in v and not isinstance(v[key], (int, float)):
                out.append(f"{where}: '{key}' must be a number")
    return out


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else "catalog.json"
    try:
        catalog = json.load(open(path, encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as e:
        sys.exit(f"{path}: {e}")
    errs = problems(catalog)
    for e in errs:
        print(f"✗ {e}", file=sys.stderr)
    if errs:
        sys.exit(f"{path}: {len(errs)} problem(s) — not uploading")
    print(f"✓ {path}: {len(catalog['videos'])} videos, captions clean")


if __name__ == "__main__":
    main()
