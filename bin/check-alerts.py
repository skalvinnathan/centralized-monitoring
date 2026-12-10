#!/usr/bin/env python3
"""Static checks for alerts/ (not a replacement for promtool, vmalert -dryRun or amtool)."""
import re
import sys
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
ALERTS = ROOT / "alerts"
RUNBOOKS = ROOT / "docs" / "runbooks.md"
SECRETS_DIR = "/etc/alertmanager/secrets/"
SEVERITIES = {"critical", "warning", "info", "none"}
DURATION = re.compile(r"^(\d+(ms|s|m|h|d|w|y))+$")
errors = []


def err(where, msg):
    errors.append(f"{where}: {msg}")


def balanced(text, pairs="()[]{}"):
    stack, close = [], {")": "(", "]": "[", "}": "{"}
    in_str = None
    prev = ""
    for ch in text:
        if in_str:
            if ch == in_str and prev != "\\":
                in_str = None
        elif ch in "\"'`":
            in_str = ch
        elif ch in "([{":
            stack.append(ch)
        elif ch in close:
            if not stack or stack.pop() != close[ch]:
                return False
        prev = ch
    return not stack and in_str is None


def tmpl_ok(text):
    return text.count("{{") == text.count("}}")


def anchors():
    if not RUNBOOKS.exists():
        err(str(RUNBOOKS), "missing")
        return set()
    return {m.group(1).strip().lower() for m in re.finditer(r"^#{1,6}\s+(.+)$", RUNBOOKS.read_text(), re.M)}


def check_rules(path, anchor_set, loki=False):
    rel = path.relative_to(ROOT)
    try:
        doc = yaml.safe_load(path.read_text())
    except yaml.YAMLError as e:
        err(rel, f"YAML error: {e}")
        return 0
    if not isinstance(doc, dict) or not isinstance(doc.get("groups"), list):
        err(rel, "no `groups` list")
        return 0
    n = 0
    names = set()
    for g in doc["groups"]:
        gname = g.get("name")
        if not gname:
            err(rel, "group without name")
            continue
        if gname in names:
            err(rel, f"duplicate group name {gname}")
        names.add(gname)
        for r in g.get("rules") or []:
            n += 1
            kind = "alert" if "alert" in r else "record" if "record" in r else None
            where = f"{rel} [{gname}/{r.get('alert') or r.get('record')}]"
            if not kind:
                err(where, "rule has neither alert nor record")
                continue
            expr = r.get("expr")
            if not expr or not str(expr).strip():
                err(where, "empty expr")
                continue
            expr = str(expr)
            if not balanced(expr):
                err(where, "unbalanced brackets or quotes in expr")
            if "nginx_ingress" in expr:
                err(where, "nginx_ingress metrics are not allowed (ingress-nginx is retired)")
            if "for" in r and not DURATION.match(str(r["for"])):
                err(where, f"bad `for` duration {r['for']!r}")
            for k, v in {**(r.get("labels") or {}), **(r.get("annotations") or {})}.items():
                if not tmpl_ok(str(v)):
                    err(where, f"unbalanced {{{{ }}}} in {k}")
            if kind == "alert":
                sev = (r.get("labels") or {}).get("severity")
                if sev not in SEVERITIES:
                    err(where, f"severity {sev!r} not in {sorted(SEVERITIES)}")
                ann = r.get("annotations") or {}
                for k in ("summary", "description", "runbook"):
                    if not ann.get(k):
                        err(where, f"missing annotation {k}")
                rb = ann.get("runbook", "")
                m = re.fullmatch(r"docs/runbooks\.md#(\S+)", rb)
                if rb and not m:
                    err(where, f"runbook must be docs/runbooks.md#<name>, got {rb}")
                elif m:
                    if m.group(1) != r["alert"].lower():
                        err(where, f"runbook anchor should be {r['alert'].lower()}")
                    if m.group(1) not in anchor_set:
                        err(where, f"runbook anchor #{m.group(1)} not found in docs/runbooks.md")
                if r["alert"] in ("Watchdog", "LogsWatchdog") and sev != "none":
                    err(where, "watchdog must have severity none")
    return n


def check_alertmanager(path):
    rel = path.relative_to(ROOT)
    text = path.read_text()
    try:
        cfg = yaml.safe_load(text)
    except yaml.YAMLError as e:
        err(rel, f"YAML error: {e}")
        return
    receivers = {r["name"] for r in cfg.get("receivers", [])}

    def walk(route, where="route"):
        rc = route.get("receiver")
        if rc and rc not in receivers:
            err(rel, f"{where}: receiver {rc!r} not defined")
        for i, sub in enumerate(route.get("routes") or []):
            walk(sub, f"{where}.routes[{i}]")
        for key in ("active_time_intervals", "mute_time_intervals"):
            for t in route.get(key) or []:
                if t not in intervals:
                    err(rel, f"{where}: unknown time interval {t!r}")

    intervals = {t["name"] for t in cfg.get("time_intervals", [])}
    if "receiver" not in cfg.get("route", {}):
        err(rel, "root route needs a receiver")
    walk(cfg.get("route", {}))

    def scan(node, where):
        if isinstance(node, dict):
            for k, v in node.items():
                if k.endswith("_file"):
                    if not (isinstance(v, str) and v.startswith(SECRETS_DIR)):
                        err(rel, f"{where}.{k} must be under {SECRETS_DIR}")
                elif k in ("url", "api_url", "webhook_url") and isinstance(v, str) and v.startswith("http"):
                    err(rel, f"{where}.{k} holds an inline URL; use {k}_file")
                elif k in ("password", "auth_password", "bearer_token", "auth_secret", "token", "routing_key", "service_key"):
                    err(rel, f"{where}.{k} is an inline secret; use a *_file field")
                scan(v, f"{where}.{k}")
        elif isinstance(node, list):
            for i, v in enumerate(node):
                scan(v, f"{where}[{i}]")

    scan(cfg.get("receivers", []), "receivers")
    scan(cfg.get("global", {}), "global")
    # Textual guard on the raw file too (catches commented-in mistakes only when active lines).
    for ln, line in enumerate(text.splitlines(), 1):
        s = line.strip()
        if s.startswith("#"):
            continue
        if re.match(r"-?\s*(url|api_url|webhook_url):\s*['\"]?https?://", s) or re.match(r"-?\s*password:", s):
            err(rel, f"line {ln}: inline secret or URL")
    # inhibit rules
    for i, ir in enumerate(cfg.get("inhibit_rules") or []):
        for k in ("source_matchers", "target_matchers", "equal"):
            if not ir.get(k):
                err(rel, f"inhibit_rules[{i}] missing {k}")
    for g in ("group_by",):
        if g not in cfg.get("route", {}):
            err(rel, "root route needs group_by")


def main():
    anchor_set = anchors()
    total = {}
    for sub, loki in (("metrics", False), ("logs", True)):
        files = sorted((ALERTS / sub).glob("*.yml"))
        if not files:
            err(f"alerts/{sub}", "no rule files")
        for f in files:
            total[str(f.relative_to(ROOT))] = check_rules(f, anchor_set, loki)
    am = ALERTS / "alertmanager.yml"
    if am.exists():
        check_alertmanager(am)
    else:
        err("alerts/alertmanager.yml", "missing")
    for f, n in total.items():
        print(f"{f}: {n} rules")
    if errors:
        print("\nFAILED")
        for e in errors:
            print(" -", e)
        sys.exit(1)
    print(f"OK: {sum(total.values())} rules")


if __name__ == "__main__":
    main()
