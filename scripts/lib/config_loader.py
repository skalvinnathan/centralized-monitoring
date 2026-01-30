#!/usr/bin/env python3
# -*- coding: utf-8 -*-

"""
Configuration loader and validator for centralized Grafana provisioning.
- Loads YAML config (with environment variable expansion)
- Performs basic schema validation
- Provides normalized structures for downstream provisioning code
"""

from __future__ import annotations

import os
import copy
import logging
from typing import Any, Dict, List, Optional

try:
    import yaml  # type: ignore
except Exception as e:
    raise SystemExit(
        "Missing dependency 'PyYAML'. Install with: pip install pyyaml"
    ) from e

logger = logging.getLogger(__name__)
logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")


def _expand_env(obj: Any) -> Any:
    """
    Recursively expand environment variables in strings (${VAR} or $VAR).
    """
    if isinstance(obj, str):
        return os.path.expandvars(obj)
    if isinstance(obj, list):
        return [_expand_env(i) for i in obj]
    if isinstance(obj, dict):
        return {k: _expand_env(v) for k, v in obj.items()}
    return obj


def load_config(path: str) -> Dict[str, Any]:
    """
    Load and validate config YAML from path, expand environment variables, and
    apply top-level environment overrides for Grafana credentials if present.
    """
    if not os.path.exists(path):
        raise FileNotFoundError(f"Config file not found: {path}")

    with open(path, "r", encoding="utf-8") as f:
        data = yaml.safe_load(f) or {}

    data = _expand_env(data)

    # Top-level Grafana overrides via env vars
    grafana = data.setdefault("grafana", {})
    grafana_auth = grafana.setdefault("auth", {})
    grafana_tls = grafana.setdefault("tls", {})

    grafana["url"] = os.environ.get("GRAFANA_URL", grafana.get("url", "")).strip()
    grafana_auth["username"] = os.environ.get("GRAFANA_USERNAME", grafana_auth.get("username", ""))
    grafana_auth["password"] = os.environ.get("GRAFANA_PASSWORD", grafana_auth.get("password", ""))
    grafana_auth["token"] = os.environ.get("GRAFANA_TOKEN", grafana_auth.get("token", ""))  # optional API token
    grafana_tls["skip_verify"] = bool(grafana_tls.get("skip_verify", False))

    # Central dashboard defaults
    central = data.setdefault("central", {})
    central.setdefault("dashboard_name", "Multi-Cluster Overview")
    central.setdefault("layout", "grid")
    central.setdefault("import_dashboards", [])

    # Normalize clusters
    clusters = data.setdefault("clusters", [])
    if not isinstance(clusters, list):
        raise ValueError("config.clusters must be a list")

    normalized_clusters: List[Dict[str, Any]] = []
    for idx, cluster in enumerate(clusters):
        c = copy.deepcopy(cluster)
        name = str(c.get("name", "")).strip()
        if not name:
            raise ValueError(f"Cluster at index {idx} is missing 'name'")

        c["name"] = name
        c["grafana_url"] = c.get("grafana_url", "")

        # datasources
        ds = c.setdefault("datasources", {})
        prom = ds.get("prometheus")
        if not prom or not str(prom.get("url", "")).strip():
            raise ValueError(f"Cluster '{name}' requires datasources.prometheus.url")

        # Normalize each DS
        for key in ["prometheus", "loki", "tempo"]:
            if key not in ds or not isinstance(ds[key], dict):
                continue
            dsd = ds[key]
            dsd["url"] = str(dsd.get("url", "")).strip()
            auth = dsd.setdefault("auth", {})
            auth_type = str(auth.get("type", "none")).strip().lower()
            if auth_type not in ("none", "basic", "bearer"):
                raise ValueError(
                    f"Cluster '{name}' datasource '{key}' has invalid auth.type '{auth_type}' "
                    f"(expected: none|basic|bearer)"
                )
            auth.setdefault("username", "")
            auth.setdefault("password", "")
            auth.setdefault("token", "")
            tls = dsd.setdefault("tls", {})
            tls["skip_verify"] = bool(tls.get("skip_verify", False))

        normalized_clusters.append(c)

    data["clusters"] = normalized_clusters

    # Final validation for grafana
    if not grafana.get("url"):
        raise ValueError("grafana.url is required")
    if not grafana_auth.get("token") and not (grafana_auth.get("username") and grafana_auth.get("password")):
        logger.info("Using basic auth for Grafana (username/password). To use an API token, set GRAFANA_TOKEN or grafana.auth.token")

    return data


def build_datasource_names(cluster_name: str) -> Dict[str, str]:
    """
    Standardized datasource display names for Grafana.
    """
    # Use "<CLUSTER_NAME>-Prometheus" etc. for all datasources
    return {
        "prometheus": f"{cluster_name}-Prometheus",
        "loki": f"{cluster_name}-Loki",
        "tempo": f"{cluster_name}-Tempo",
        "alertmanager": f"{cluster_name}-Alertmanager",
    }


def collect_import_inputs(dashboard_json: Dict[str, Any], ds_names: Dict[str, str]) -> List[Dict[str, Any]]:
    """
    Build 'inputs' mapping for /api/dashboards/import based on the dashboard's __inputs section.
    Will map typical DS aliases (e.g., DS_PROMETHEUS) to the cluster's named datasources.
    """
    inputs = []
    if not isinstance(dashboard_json, dict):
        return inputs

    defined = dashboard_json.get("__inputs", []) or []
    for inp in defined:
        # Common keys: name, type, pluginId
        name = inp.get("name")
        typ = inp.get("type")
        plugin = inp.get("pluginId")
        if not name or not typ:
            continue

        # Heuristics: map any prometheus datasource to our cluster prometheus ds name
        if typ == "datasource":
            if (plugin or "").lower() == "prometheus" or "PROMETHEUS" in str(name).upper():
                inputs.append({
                    "name": name,
                    "type": "datasource",
                    "pluginId": "prometheus",
                    "value": ds_names["prometheus"],
                })
            elif (plugin or "").lower() == "loki" or "LOKI" in str(name).upper():
                inputs.append({
                    "name": name,
                    "type": "datasource",
                    "pluginId": "loki",
                    "value": ds_names["loki"],
                })
            elif (plugin or "").lower() == "tempo" or "TEMPO" in str(name).upper():
                inputs.append({
                    "name": name,
                    "type": "datasource",
                    "pluginId": "tempo",
                    "value": ds_names["tempo"],
                })
            else:
                # Unknown datasource; leave unmapped
                pass

    return inputs


def cluster_iter(config: Dict[str, Any]) -> List[Dict[str, Any]]:
    """
    Helper to iterate over normalized clusters.
    """
    return list(config.get("clusters", []))


def central_prefs(config: Dict[str, Any]) -> Dict[str, Any]:
    """
    Helper to get central preferences (dashboard name, layout, import dashboards list).
    """
    central = config.get("central", {}) or {}
    central.setdefault("dashboard_name", "Multi-Cluster Overview")
    central.setdefault("layout", "grid")
    central.setdefault("import_dashboards", [])
    return central


def grafana_settings(config: Dict[str, Any]) -> Dict[str, Any]:
    """
    Helper to get Grafana connection settings.
    """
    g = config.get("grafana", {}) or {}
    auth = g.get("auth", {}) or {}
    tls = g.get("tls", {}) or {}
    return {
        "url": g.get("url", ""),
        "username": auth.get("username", ""),
        "password": auth.get("password", ""),
        "token": auth.get("token", ""),
        "tls_skip_verify": bool(tls.get("skip_verify", False)),
    }