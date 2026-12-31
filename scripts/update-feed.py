#!/usr/bin/env python3
"""Updates apps.json (SideStore / AltStore source feed) for a new Aeri iOS release."""
import json
import sys
from pathlib import Path


def main() -> None:
    if len(sys.argv) < 6:
        raise SystemExit("Usage: update-feed.py <version> <date_iso> <download_url> <size_bytes> <icon_url>")

    version, date_iso, download_url, size_str, icon_url = sys.argv[1:6]
    size_bytes = int(size_str)

    feed_path = Path("apps.json")
    existing_versions = []
    if feed_path.exists():
        try:
            old = json.loads(feed_path.read_text(encoding="utf-8"))
            existing_versions = old.get("apps", [{}])[0].get("versions", [])
        except Exception:
            existing_versions = []

    new_entry = {
        "version": version,
        "date": date_iso,
        "localizedDescription": f"Phiên bản Aeri iOS v{version} — nghe YouTube Music độc lập, tải Offline .m4a và đồng bộ Aeri Link với PC.",
        "downloadURL": download_url,
        "size": size_bytes,
        "minOSVersion": "17.0",
    }

    versions = [new_entry] + [v for v in existing_versions if v.get("version") != version]
    versions = versions[:10]

    source = {
        "name": "Aeri iOS Feed",
        "identifier": "app.aerimusic.ios.source",
        "subtitle": "Nghe YouTube Music độc lập, Offline & Aeri Link Spotify Connect cho iPhone",
        "iconURL": icon_url,
        "apps": [
            {
                "name": "Aeri",
                "bundleIdentifier": "app.aerimusic.ios",
                "developerName": "Aeri Open Source",
                "subtitle": "YouTube Music Native + Offline + Aeri Link PC Sync",
                "localizedDescription": "Ứng dụng Aeri bản địa cho iPhone: nghe nhạc độc lập không cần bật PC, tải nghe Offline (.m4a + lyrics), điều khiển loa PC và chuyển thiết bị PC <-> iPhone như Spotify Connect.",
                "iconURL": icon_url,
                "tintColor": "#FF4E45",
                "versions": versions,
            }
        ],
    }
    feed_path.write_text(json.dumps(source, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"Updated apps.json with v{version} ({size_bytes} bytes)")


if __name__ == "__main__":
    main()
