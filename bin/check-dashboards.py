#!/usr/bin/env python3
"""Validate every dashboards/**/*.json against the contract in docs/interfaces.md.

Checks: valid JSON; uid present, unique, at most 40 characters; no top-level
"id"; no "__inputs"; a "datasource" and a "cluster" template variable; no
hardcoded datasource uid (only ${datasource}, ${loki}, ${tempo} and the built-in
Grafana / Mixed / Dashboard datasources); no Angular panel types; file size
under 900 KB (Kubernetes ConfigMap limit is 1 MiB).

Usage: python3 bin/check-dashboards.py [dashboards-dir]
Exit code 0 when everything passes, 1 otherwise. Needs only the Python 3 standard library.
"""
import json
import os
import re
import sys

MAX_BYTES = 900 * 1024
MAX_UID = 40
ALLOWED_DS_UIDS = {
    "${datasource}", "${loki}", "${tempo}", "$datasource", "$loki", "$tempo",
    "-- Grafana --", "-- Mixed --", "-- Dashboard --",
    "grafana",  # the built-in annotation datasource is stored with this uid
}
ANGULAR = {"graph", "singlestat", "table-old", "grafana-piechart-panel", "grafana-worldmap-panel"}
REQUIRED_VARS = ("datasource", "cluster")
# Old top-level files kept until the lead removes them: skipped.
SKIP = {"6417.json", "15196.json", "15760.json"}


def walk_panels(panels):
    for p in panels or []:
        yield p
        for sub in walk_panels(p.get("panels")):
            yield sub


def walk_ds(obj, path, out):
    """Collect every datasource reference: {"datasource": {"uid": ...}} or a plain string."""
    if isinstance(obj, dict):
        for k, v in obj.items():
            if k == "datasource":
                if isinstance(v, dict) and "uid" in v:
                    out.append((path + "/datasource", v["uid"]))
                elif isinstance(v, str):
                    out.append((path + "/datasource", v))
            walk_ds(v, path + "/" + str(k), out)
    elif isinstance(obj, list):
        for i, v in enumerate(obj):
            walk_ds(v, "%s[%d]" % (path, i), out)


def check(path, seen_uids):
    errs = []
    size = os.path.getsize(path)
    if size >= MAX_BYTES:
        errs.append("file is %d KB, limit is %d KB (ConfigMap size)" % (size // 1024, MAX_BYTES // 1024))
    try:
        with open(path, encoding="utf-8") as f:
            d = json.load(f)
    except Exception as e:  # noqa: BLE001
        return ["invalid JSON: %s" % e]
    if not isinstance(d, dict):
        return ["top level is not an object"]

    uid = d.get("uid")
    if not isinstance(uid, str) or not uid:
        errs.append("missing uid")
    else:
        if len(uid) > MAX_UID:
            errs.append("uid %r is %d characters, limit is %d" % (uid, len(uid), MAX_UID))
        if not re.match(r"^[A-Za-z0-9_-]+$", uid):
            errs.append("uid %r should use only letters, digits, '-' and '_'" % uid)
        if uid in seen_uids:
            errs.append("uid %r already used by %s" % (uid, seen_uids[uid]))
        else:
            seen_uids[uid] = path
    if not d.get("title"):
        errs.append("missing title")
    if "id" in d:
        errs.append("top-level \"id\" present: remove it (Grafana assigns ids)")
    for k in ("__inputs", "__requires", "__elements"):
        if k in d:
            errs.append("%r present: export for sharing externally is not allowed, remove it" % k)

    names = {v.get("name"): v for v in d.get("templating", {}).get("list", [])}
    for n in REQUIRED_VARS:
        if n not in names:
            errs.append("missing template variable %r" % n)
    v = names.get("datasource")
    if v is not None and v.get("type") != "datasource":
        errs.append("variable 'datasource' must be of type datasource, found %r" % v.get("type"))
    v = names.get("cluster")
    if v is not None:
        if not v.get("multi"):
            errs.append("variable 'cluster' must be multi-select")
        if not v.get("includeAll"):
            errs.append("variable 'cluster' must include the All option")

    refs = []
    walk_ds(d, "", refs)
    for where, ref in refs:
        if ref not in ALLOWED_DS_UIDS:
            errs.append("hardcoded datasource %r at %s (use ${datasource}, ${loki} or ${tempo})" % (ref, where))

    for p in walk_panels(d.get("panels")):
        if p.get("type") in ANGULAR:
            errs.append("Angular panel type %r in panel %r (removed in Grafana 12)" % (p["type"], p.get("title")))
        if p.get("libraryPanel"):
            errs.append("library panel in %r: not portable, inline it" % p.get("title"))
    return errs


def main():
    root = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "dashboards")
    root = os.path.normpath(root)
    files = []
    for dirpath, _, names in os.walk(root):
        for n in sorted(names):
            if not n.endswith(".json"):
                continue
            full = os.path.join(dirpath, n)
            if os.path.dirname(full) == root and n in SKIP:
                continue
            files.append(full)
    files.sort()
    if not files:
        print("no dashboards found under %s" % root)
        return 1
    seen, bad = {}, 0
    for f in files:
        rel = os.path.relpath(f, root)
        if os.path.dirname(f) == root:
            errs = ["JSON files must sit in a folder: dashboards/<Folder Name>/%s" % os.path.basename(f)]
        else:
            errs = check(f, seen)
        if errs:
            bad += 1
            print("FAIL %s" % rel)
            for e in errs:
                print("     - %s" % e)
        else:
            print("ok   %s" % rel)
    print("\n%d dashboards checked, %d failed" % (len(files), bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
