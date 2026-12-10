#!/usr/bin/env python3
"""Загружает видео App Preview версии 1.2 (appstore/1.2/preview/iphone_<lang>.mp4) первым в набор IPHONE_67.
Английское — en-US/en-GB/en-AU/en-CA, испанское — es-ES/es-MX; остальные языки показывают видео основного языка.
На проверку НЕ отправляет. Запуск: python3 tools/appstore_preview_upload_12.py"""
import hashlib
import pathlib
import sys
import time
import urllib.request

sys.path.insert(0, str(pathlib.Path.home() / "Desktop/App/Uni/Tools"))
import asc  # noqa: E402

APP, VERSION = "6813677835", "1.2"
ROOT = pathlib.Path(__file__).resolve().parent.parent / "appstore" / "1.2" / "preview"
BYLOC = {"en-US": "en", "en-GB": "en", "en-AU": "en", "en-CA": "en", "es-ES": "es", "es-MX": "es"}
TYPE = "IPHONE_67"


def upload(loc_id, locale, lang):
    f = ROOT / f"iphone_{lang}.mp4"
    data = f.read_bytes()
    set_id = None
    for s in asc.call("GET", f"/v1/appStoreVersionLocalizations/{loc_id}/appPreviewSets").get("data", []):
        if s["attributes"]["previewType"] == TYPE:
            set_id = s["id"]
            for p in asc.call("GET", f"/v1/appPreviewSets/{set_id}/appPreviews").get("data", []):
                asc.call("DELETE", f"/v1/appPreviews/{p['id']}")
    if set_id is None:
        r = asc.call("POST", "/v1/appPreviewSets", {"data": {"type": "appPreviewSets", "attributes": {"previewType": TYPE},
                     "relationships": {"appStoreVersionLocalization": {"data": {"type": "appStoreVersionLocalizations", "id": loc_id}}}}})
        if "http" in r:
            return f"{locale}: набор {r['http']} {r['body'][:200]}"
        set_id = r["data"]["id"]
    r = asc.call("POST", "/v1/appPreviews", {"data": {"type": "appPreviews",
                 "attributes": {"fileName": f.name, "fileSize": len(data), "mimeType": "video/mp4", "previewFrameTimeCode": "00:00:01:00"},
                 "relationships": {"appPreviewSet": {"data": {"type": "appPreviewSets", "id": set_id}}}}})
    if "http" in r:
        return f"{locale}: {r['http']} {r['body'][:300]}"
    for op in r["data"]["attributes"]["uploadOperations"]:
        req = urllib.request.Request(op["url"], method=op["method"], data=data[op["offset"]:op["offset"] + op["length"]],
                                     headers={h["name"]: h["value"] for h in op["requestHeaders"]})
        urllib.request.urlopen(req, timeout=300).read()
    pid = r["data"]["id"]
    r2 = asc.call("PATCH", f"/v1/appPreviews/{pid}", {"data": {"type": "appPreviews", "id": pid,
                  "attributes": {"uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()}}})
    return f"{locale}: загружено" if "http" not in r2 else f"{locale}: commit {r2['http']} {r2['body'][:200]}"


def main():
    vid = asc.version_id(APP, VERSION)
    locs = {l["attributes"]["locale"]: l["id"] for l in
            asc.call("GET", f"/v1/appStoreVersions/{vid}/appStoreVersionLocalizations?limit=200")["data"]}
    for loc, lang in BYLOC.items():
        if loc in locs:
            print(upload(locs[loc], loc, lang), flush=True)
    time.sleep(60)  # Apple обрабатывает видео
    for loc in BYLOC:
        for s in asc.call("GET", f"/v1/appStoreVersionLocalizations/{locs[loc]}/appPreviewSets").get("data", []):
            for p in asc.call("GET", f"/v1/appPreviewSets/{s['id']}/appPreviews").get("data", []):
                print(loc, (p["attributes"].get("assetDeliveryState") or {}).get("state"), (p["attributes"].get("assetDeliveryState") or {}).get("errors"))


if __name__ == "__main__":
    main()
