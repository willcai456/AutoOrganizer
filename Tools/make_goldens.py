#!/usr/bin/env python3
"""Record the legacy Python organizer's outputs as golden fixtures for the Swift port.

Usage: python3 -I Tools/make_goldens.py <path to legacy app.py>
Writes Tests/OrganizerCoreTests/Fixtures/goldens.json. Never touches real media folders:
the fixture tree is built in a temporary directory and the legacy module's folder
constants are redirected there before anything runs.
"""
import importlib.util
import json
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
FIXTURES = HERE / "Tests/OrganizerCoreTests/Fixtures"


def load_legacy(path):
    spec = importlib.util.spec_from_file_location("legacy_app", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def main():
    app = load_legacy(sys.argv[1])
    app._movie_audio_languages = lambda media_paths: set()  # goldens are ffprobe-independent
    names = json.loads((FIXTURES / "names.json").read_text(encoding="utf-8"))
    tree = json.loads((FIXTURES / "tree.json").read_text(encoding="utf-8"))
    out = {}

    out["episodes"] = {p: (list(r) if (r := app.parse_episode_name(p)) else None) for p in names["episode_paths"]}
    out["season_folders"] = {n: app.season_folder_number(n) for n in names["season_folders"]}
    out["clean_titles"] = {n: app.clean_show_title(n) for n in names["clean_titles"]}
    out["episode_numbers"] = {n: app.tv_episode_number_for_file(Path(n)) for n in names["episode_numbers"]}
    # Names that do not exist on disk are evaluated as directory names (Path.name).
    out["movie_names"] = {}
    for n in names["movie_names"]:
        year, runs = app._movie_name_evidence(Path(n))
        out["movie_names"][n] = {"year": year, "runs": [list(r) for r in runs]}

    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp).resolve()
        sources = []
        for sid, files in tree["sources"].items():
            base = root / "sources" / sid
            base.mkdir(parents=True)
            for rel in files:
                f = base / rel
                f.parent.mkdir(parents=True, exist_ok=True)
                f.write_bytes(b"")
            sources.append({"id": sid, "name": sid, "path": str(base)})
        destinations = []
        for d in app.DESTINATIONS:
            base = root / "library" / d["id"]
            base.mkdir(parents=True)
            for rel in tree["library"].get(d["id"], []):
                f = base / rel
                f.parent.mkdir(parents=True, exist_ok=True)
                f.write_bytes(b"")
            destinations.append({**d, "path": str(base)})
        app.SOURCE_FOLDERS[:] = sources
        app.DESTINATIONS[:] = destinations

        def rel(p):
            return str(Path(p)).replace(str(root) + "/", "")

        data = app.empty_data()
        for source in sources:
            for unit in app.discover_media_units(Path(source["path"])):
                path = unit["path"]
                media_paths = unit.get("paths", [path])
                if app.contains_download_marker(path) or any(app.contains_download_marker(m) for m in media_paths):
                    continue
                count = int(unit.get("episode_count", 0) or 0)
                item = {"id": app.media_unit_id(unit), "name": unit["name"], "path": str(path), "source": source["id"],
                        "folder": source["path"], "episode_count": count}
                if count or unit.get("series_evidence"):
                    item["review_type"] = "tv"
                    item["guesses"] = app.review_suggestions(item)
                else:
                    item["review_type"] = "movie"
                    item["guesses"] = app.movie_review_suggestions(item)
                if unit.get("paths"):
                    item["paths"] = [str(m) for m in media_paths]
                data["queue"].append(item)
        app.group_queued_episodes(data)
        items = []
        for item in data["queue"]:
            items.append({
                "name": item["name"],
                "path": rel(item["path"]),
                "paths": sorted(rel(p) for p in item.get("paths", [])),
                "review_type": item["review_type"],
                "episode_count": item.get("episode_count", 0),
                "guesses": item["guesses"],
            })
        out["queue"] = sorted(items, key=lambda i: (i["name"], i["path"]))

    (FIXTURES / "goldens.json").write_text(json.dumps(out, ensure_ascii=False, indent=2, sort_keys=True), encoding="utf-8")
    print(f"wrote {len(out['queue'])} queue items")


if __name__ == "__main__":
    main()
