#!/usr/bin/env python3
# -*- coding: utf-8 -*-

"""
Provision a centralized Grafana:
- Ensures per-cluster folders
- Upserts Prometheus/Loki/Tempo/Alertmanager datasources per cluster
- Imports Kubernetes Prometheus dashboard (e.g., 13105) per cluster into its folder
- Builds a central Multi-Cluster Overview dashboard with status, pods, nodes, and deep links

Idempotent:
- Searches by names (folder titles, datasource names, central dashboard UID/title)
- Overwrites dashboards where appropriate
- Re-runs update resources without duplicating

Usage:
    python3 scripts/provision_grafana.py --config config/clusters.yaml
    python3 scripts/provision_grafana.py --config config/clusters.yaml --dry-run
"""

from __future__ import annotations

import argparse
import json
import logging
import os
import sys
from typing import Any, Dict, List, Optional

import requests

# Ensure repository root is importable for 'scripts.lib.*'
REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
if REPO_ROOT not in sys.path:
    sys.path.insert(0, REPO_ROOT)

from scripts.lib.grafana_client import GrafanaClient, folder_id_from  # noqa: E402
from scripts.lib.config_loader import (  # noqa: E402
    load_config,
    cluster_iter,
    grafana_settings,
    central_prefs,
    build_datasource_names,
    collect_import_inputs,
)
from scripts.lib.dashboard_builder import build_overview_dashboard  # noqa: E402


logger = logging.getLogger("provision")
logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")


def download_dashboard_remote(dashboard_id: int) -> Dict[str, Any]:
    """
    Download dashboard JSON from grafana.com latest revision.
    """
    url = f"https://grafana.com/api/dashboards/{dashboard_id}/revisions/latest/download"
    resp = requests.get(url, timeout=60)
    resp.raise_for_status()
    return resp.json()


def load_dashboard_local(path: str) -> Dict[str, Any]:
    """
    Load a local dashboard JSON from the repository.
    """
    with open(path, "r", encoding="utf-8") as f:
        return json.load(f)


def resolve_import_dashboard_json(
    dash_spec: Dict[str, Any],
) -> Dict[str, Any]:
    """
    Resolve a dashboard spec to a JSON dict.
    dash_spec keys: id (int), name (str), source ('remote'|'local'), local_path (str)
    """
    source = str(dash_spec.get("source", "remote")).lower().strip()
    dash_id = int(dash_spec.get("id", 0))
    local_path = str(dash_spec.get("local_path", "")).strip()
    if source == "local":
        if not local_path:
            raise ValueError(f"Dashboard spec with source=local requires local_path: {dash_spec}")
        return load_dashboard_local(local_path)
    # default: remote
    if dash_id <= 0:
        raise ValueError(f"Dashboard spec requires a valid numeric id: {dash_spec}")
    return download_dashboard_remote(dash_id)


def mutate_dashboard_for_cluster(
    dash_json: Dict[str, Any],
    new_title: str,
) -> Dict[str, Any]:
    """
    Mutate dashboard JSON to make it cluster-specific:
    - Set a unique, stable title including the cluster name
    - Drop UID to let Grafana assign a unique one per cluster (avoids conflicts)
    """
    dj = json.loads(json.dumps(dash_json))  # deep copy
    dj["title"] = new_title
    # Remove UID to avoid collisions
    if "uid" in dj:
        dj.pop("uid", None)
    # Some dashboards include 'id' which should not be posted back; Grafana assigns new id.
    if "id" in dj:
        dj.pop("id", None)
    return dj


def ensure_cluster_datasources(
    client: GrafanaClient,
    cluster_name: str,
    ds_config: Dict[str, Any],
    dry_run: bool = False,
) -> Dict[str, Any]:
    """
    Ensure Prometheus/Loki/Tempo/Alertmanager datasources exist for a cluster.
    Returns dict with names and resolved Grafana datasource UIDs.
    """
    names = build_datasource_names(cluster_name)
    result: Dict[str, Any] = {
        "names": names,
        "uids": {},  # prometheus/loki/tempo/alertmanager -> uid
    }

    # Prometheus (required)
    prom = ds_config.get("prometheus") or {}
    prom_url = prom.get("url", "")
    prom_auth = prom.get("auth", {}) or {}
    prom_tls = prom.get("tls", {}) or {}
    prom_payload = GrafanaClient.build_prometheus_payload(
        name=names["prometheus"],
        url=prom_url,
        auth_type=prom_auth.get("type", "none"),
        username=prom_auth.get("username", ""),
        password=prom_auth.get("password", ""),
        token=prom_auth.get("token", ""),
        tls_skip_verify=bool(prom_tls.get("skip_verify", False)),
    )
    if dry_run:
        logger.info("[DRY-RUN] Upsert Prometheus DS: %s", json.dumps(prom_payload))
    else:
        client.upsert_datasource(prom_payload)

    # Loki (optional)
    if "loki" in ds_config and isinstance(ds_config["loki"], dict):
        loki = ds_config["loki"]
        loki_payload = GrafanaClient.build_loki_payload(
            name=names["loki"],
            url=loki.get("url", ""),
            auth_type=loki.get("auth", {}).get("type", "none"),
            username=loki.get("auth", {}).get("username", ""),
            password=loki.get("auth", {}).get("password", ""),
            token=loki.get("auth", {}).get("token", ""),
            tls_skip_verify=bool(loki.get("tls", {}).get("skip_verify", False)),
        )
        if dry_run:
            logger.info("[DRY-RUN] Upsert Loki DS: %s", json.dumps(loki_payload))
        else:
            client.upsert_datasource(loki_payload)

    # Tempo (optional)
    if "tempo" in ds_config and isinstance(ds_config["tempo"], dict):
        tempo = ds_config["tempo"]
        tempo_payload = GrafanaClient.build_tempo_payload(
            name=names["tempo"],
            url=tempo.get("url", ""),
            auth_type=tempo.get("auth", {}).get("type", "none"),
            username=tempo.get("auth", {}).get("username", ""),
            password=tempo.get("auth", {}).get("password", ""),
            token=tempo.get("auth", {}).get("token", ""),
            tls_skip_verify=bool(tempo.get("tls", {}).get("skip_verify", False)),
        )
        if dry_run:
            logger.info("[DRY-RUN] Upsert Tempo DS: %s", json.dumps(tempo_payload))
        else:
            client.upsert_datasource(tempo_payload)

    # Alertmanager (optional)
    if "alertmanager" in ds_config and isinstance(ds_config["alertmanager"], dict):
        alertmanager = ds_config["alertmanager"]
        alertmanager_payload = GrafanaClient.build_alertmanager_payload(
            name=names["alertmanager"],
            url=alertmanager.get("url", ""),
            auth_type=alertmanager.get("auth", {}).get("type", "none"),
            username=alertmanager.get("auth", {}).get("username", ""),
            password=alertmanager.get("auth", {}).get("password", ""),
            token=alertmanager.get("auth", {}).get("token", ""),
            tls_skip_verify=bool(alertmanager.get("tls", {}).get("skip_verify", False)),
        )
        if dry_run:
            logger.info("[DRY-RUN] Upsert Alertmanager DS: %s", json.dumps(alertmanager_payload))
        else:
            client.upsert_datasource(alertmanager_payload)

    # Resolve UIDs (post-upsert)
    if dry_run:
        # UIDs unknown in dry-run; leave empty
        return result

    # Re-list datasources and pick UIDs
    dss = client.list_datasources()
    for ds in dss:
        ds_name = ds.get("name", "")
        if ds_name == names["prometheus"]:
            result["uids"]["prometheus"] = ds.get("uid", "")
        elif ds_name == names.get("loki"):
            result["uids"]["loki"] = ds.get("uid", "")
        elif ds_name == names.get("tempo"):
            result["uids"]["tempo"] = ds.get("uid", "")
        elif ds_name == names.get("alertmanager"):
            result["uids"]["alertmanager"] = ds.get("uid", "")

    return result


def import_cluster_dashboards(
    client: GrafanaClient,
    grafana_base_url: str,
    cluster_name: str,
    folder_id: Optional[int],
    import_specs: List[Dict[str, Any]],
    ds_names: Dict[str, str],
    dry_run: bool = False,
) -> List[Dict[str, Any]]:
    """
    Import dashboards for the cluster and return list of dicts with:
      - name, uid, url
    """
    imported: List[Dict[str, Any]] = []
    for spec in import_specs:
        # Resolve dashboard JSON
        try:
            dash_json = resolve_import_dashboard_json(spec)
        except Exception as e:
            logger.error("Failed to resolve dashboard spec %s: %s", spec, e)
            continue

        title_base = str(spec.get("name", f"Dashboard {spec.get('id', '')}")).strip()
        new_title = f"{title_base} ({cluster_name})"
        dash_json = mutate_dashboard_for_cluster(dash_json, new_title)

        # Build inputs mapping using datasource names
        inputs = collect_import_inputs(dash_json, ds_names)

        # Patch all panels' datasource fields to use the correct "<CLUSTER_NAME>-Prometheus", "<CLUSTER_NAME>-Loki", etc.
        # This ensures that even dashboards with hardcoded datasources are rewired.
        for panel in dash_json.get("panels", []):
            # Always set the default datasource for all panels
            if "prometheus" in ds_names:
                if isinstance(panel.get("datasource"), dict):
                    panel["datasource"]["name"] = ds_names["prometheus"]
                else:
                    panel["datasource"] = ds_names["prometheus"]
            if "loki" in ds_names and panel.get("type") == "loki":
                if isinstance(panel.get("datasource"), dict):
                    panel["datasource"]["name"] = ds_names["loki"]
                else:
                    panel["datasource"] = ds_names["loki"]
            if "tempo" in ds_names and panel.get("type") == "tempo":
                if isinstance(panel.get("datasource"), dict):
                    panel["datasource"]["name"] = ds_names["tempo"]
                else:
                    panel["datasource"] = ds_names["tempo"]

        # Also set the dashboard's "__inputs" and "templating" variables to default to the correct datasource
        if "__inputs" in dash_json:
            for inp in dash_json["__inputs"]:
                if inp.get("type") == "datasource" and inp.get("pluginId") == "prometheus":
                    inp["value"] = ds_names["prometheus"]
        if "templating" in dash_json and "list" in dash_json["templating"]:
            for var in dash_json["templating"]["list"]:
                if var.get("type") == "datasource" and var.get("query") == "prometheus":
                    var["current"] = {"text": ds_names["prometheus"], "value": ds_names["prometheus"]}
                    var["options"] = [{"text": ds_names["prometheus"], "value": ds_names["prometheus"], "selected": True}]

        if dry_run:
            logger.info("[DRY-RUN] Import dashboard '%s' into folder_id=%s with inputs=%s", new_title, folder_id, inputs)
            imported.append({"name": new_title, "uid": "", "url": ""})
            continue

        # Import
        try:
            resp = client.import_dashboard(dash_json, folder_id=folder_id, inputs=inputs, overwrite=True)
        except Exception as e:
            logger.error("Import failed for '%s': %s", new_title, e)
            continue

        # Try to extract uid/url from response
        uid = resp.get("uid") or (resp.get("dashboard", {}) or {}).get("uid") or ""
        url = resp.get("url") or (resp.get("dashboard", {}) or {}).get("url") or ""

        # If URL is empty but we have a UID, construct the URL manually
        if not url and uid:
            url = f"/d/{uid}"

        if url and url.startswith("/"):
            url = f"{grafana_base_url}{url}"

        imported.append({"name": new_title, "uid": uid, "url": url})
        logger.info("Imported dashboard '%s': uid=%s url=%s", new_title, uid, url)

    return imported


def ensure_central_overview_dashboard(
    client: GrafanaClient,
    title: str,
    clusters: List[Dict[str, Any]],
    folder_id: Optional[int],
    dry_run: bool = False,
) -> Dict[str, Any]:
    """
    Build and upsert the central overview dashboard.
    clusters items:
      - name: str
      - prometheus_uid: str
      - link_url: str (optional)
    """
    dash_json = build_overview_dashboard(title=title, clusters=clusters, uid="multi-cluster-overview")

    if dry_run:
        logger.info("[DRY-RUN] Upsert central overview dashboard '%s' into folder_id=%s", title, folder_id)
        return {"uid": dash_json.get("uid", ""), "url": ""}

    try:
        resp = client.upsert_dashboard(dash_json, folder_id=folder_id, overwrite=True, message="Central overview upsert")
    except Exception as e:
        logger.error("Failed to upsert central dashboard '%s': %s", title, e)
        raise

    uid = (resp.get("uid") or (resp.get("dashboard", {}) or {}).get("uid") or dash_json.get("uid") or "")
    url = resp.get("url") or (resp.get("dashboard", {}) or {}).get("url") or ""
    return {"uid": uid, "url": url}


def main() -> int:
    parser = argparse.ArgumentParser(description="Provision centralized Grafana for multi-cluster observability")
    parser.add_argument("--config", required=True, help="Path to YAML configuration (e.g., config/clusters.yaml)")
    parser.add_argument("--dry-run", action="store_true", help="Print planned changes without applying")
    parser.add_argument("--central-folder", default="", help="Optional folder name to place the central overview dashboard (default: root)")
    args = parser.parse_args()

    # Load configuration
    try:
        cfg = load_config(args.config)
    except Exception as e:
        logger.error("Config load/validation failed: %s", e)
        return 2

    gset = grafana_settings(cfg)
    central = central_prefs(cfg)
    grafana_url = gset["url"]

    logger.info("Connecting to Grafana at %s", grafana_url)
    client = GrafanaClient(
        base_url=grafana_url,
        username=gset.get("username") or None,
        password=gset.get("password") or None,
        token=gset.get("token") or None,
        tls_skip_verify=bool(gset.get("tls_skip_verify", False)),
        timeout=60,
    )

    # Health check
    try:
        if args.dry_run:
            logger.info("[DRY-RUN] Would call /api/health")
        else:
            health = client.health()
            logger.info("Grafana health: %s", health)
    except Exception as e:
        logger.error("Grafana health check failed: %s", e)
        return 3

    # Optional central folder
    central_folder_id: Optional[int] = None
    if args.central_folder.strip():
        if args.dry_run:
            logger.info("[DRY-RUN] Ensure central folder: %s", args.central_folder.strip())
        else:
            cfolder = client.ensure_folder(args.central_folder.strip())
            central_folder_id = folder_id_from(cfolder)
            logger.info("Central folder ensured: id=%s", central_folder_id)

    # Iterate clusters
    overview_clusters: List[Dict[str, Any]] = []
    all_import_specs: List[Dict[str, Any]] = central.get("import_dashboards", []) or []

    for cl in cluster_iter(cfg):
        cname = cl.get("name")
        logger.info("Processing cluster: %s", cname)

        # Filter dashboards based on available datasources for this cluster
        cluster_datasources = cl.get("datasources", {})
        import_specs = []
        for spec in all_import_specs:
            ds_type = spec.get("datasource_type", "prometheus").lower()
            # Import dashboard if the required datasource is configured
            if ds_type in cluster_datasources:
                import_specs.append(spec)
                logger.info("  Including dashboard %s (requires %s)", spec.get("name"), ds_type)
            else:
                logger.info("  Skipping dashboard %s (requires %s, not configured)", spec.get("name"), ds_type)

        # Ensure per-cluster folder (use just the cluster name, not "Cluster: <name>")
        folder_title = f"{cname}"
        if args.dry_run:
            logger.info("[DRY-RUN] Ensure folder: %s", folder_title)
            cf_id = None
            cf_uid = None
        else:
            cfolder = client.ensure_folder(folder_title)
            cf_id = folder_id_from(cfolder)
            cf_uid = cfolder.get("uid", "")
            logger.info("Cluster folder ensured: id=%s uid=%s title=%s", cf_id, cf_uid, folder_title)

        # Datasources
        ds_result = ensure_cluster_datasources(
            client=client,
            cluster_name=cname,
            ds_config=cl.get("datasources", {}),
            dry_run=args.dry_run,
        )
        prom_uid = ds_result.get("uids", {}).get("prometheus", "")

        # Import dashboards per cluster
        imported = import_cluster_dashboards(
            client=client,
            grafana_base_url=grafana_url,
            cluster_name=cname,
            folder_id=cf_id,
            import_specs=import_specs,
            ds_names=ds_result["names"],
            dry_run=args.dry_run,
        )

        # Find specific dashboard URLs
        pods_dashboard_url = ""
        folder_url = ""

        if imported:
            # Find "Kubernetes Views Pods" dashboard
            for item in imported:
                if "Kubernetes Views Pods" in item.get("name", ""):
                    pods_dashboard_url = item.get("url", "") or ""
                    break

            # If not found, use first dashboard as fallback
            if not pods_dashboard_url and imported:
                pods_dashboard_url = imported[0].get("url", "") or ""

        # Construct folder URL from cluster folder
        if cf_uid:
            folder_url = f"/dashboards/f/{cf_uid}"

        overview_clusters.append({
            "name": cname,
            "prometheus_uid": prom_uid,
            "link_url": pods_dashboard_url,
            "folder_url": folder_url,
            "region": cl.get("region", "N/A"),
            "status": cl.get("status", "N/A"),
            "monitor": cl.get("monitor", "N/A"),
            "nodes": cl.get("nodes", "N/A"),
            "pools": cl.get("pools", "N/A"),
            "pods": cl.get("pods", "N/A"),
            "dashboard": cl.get("dashboard", pods_dashboard_url),
        })

    # Build and upsert central overview dashboard
    central_title = central.get("dashboard_name", "Multi-Cluster Overview")
    central_result = ensure_central_overview_dashboard(
        client=client,
        title=central_title,
        clusters=overview_clusters,
        folder_id=central_folder_id,
        dry_run=args.dry_run,
    )
    if central_result.get("url"):
        url = central_result["url"]
        if url.startswith("/"):
            url = f"{grafana_url}{url}"
        logger.info("Central dashboard available at: %s", url)

    # Persist minimal state for reference
    state_dir = os.path.join(REPO_ROOT, "state")
    os.makedirs(state_dir, exist_ok=True)
    state_path = os.path.join(state_dir, "state.json")
    state = {
        "grafana_url": grafana_url,
        "central_dashboard": central_result,
        "clusters": overview_clusters,
    }
    try:
        with open(state_path, "w", encoding="utf-8") as f:
            json.dump(state, f, indent=2)
        logger.info("Wrote state to %s", state_path)
    except Exception as e:
        logger.warning("Failed to write state file: %s", e)

    logger.info("Provisioning complete")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())