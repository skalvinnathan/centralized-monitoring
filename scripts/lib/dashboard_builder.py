#!/usr/bin/env python3
# -*- coding: utf-8 -*-

"""
Dashboard builder for the centralized Multi-Cluster Overview.

Builds a programmatic Grafana dashboard JSON that arranges per-cluster panels:
- Status (Up/Down via sum(up))
- Pods (sum(kube_pod_info) by default)
- Nodes (count(kube_node_info) by default)
- Link (markdown to the cluster's imported dashboard, e.g. 13105)

Each cluster row uses its own Prometheus datasource UID so queries execute against
the correct cluster.

Usage:
    clusters = [
        {
            "name": "prod",
            "prometheus_uid": "ds_uid_here",
            "link_url": "grafana/d/uid?orgId=1",  # optional
        },
        ...
    ]
    dashboard = build_overview_dashboard("Multi-Cluster Overview", clusters)
"""

from __future__ import annotations

from typing import Any, Dict, List, Optional


# Grafana default grid is 24 columns. We'll use 4 panels per row (6 cols each).
GRID_COLUMNS = 24
PANEL_WIDTH = 6
PANEL_HEIGHT = 8  # reasonable default height


def _grid_position(col_index: int, row_index: int, width: int = PANEL_WIDTH, height: int = PANEL_HEIGHT) -> Dict[str, int]:
    """
    Compute grid position for a panel given its column index (0..3) and row index (0..N),
    assuming 4 panels per row.
    """
    x = col_index * width
    y = row_index * height
    return {"x": x, "y": y, "w": width, "h": height}


def _stat_panel(
    panel_id: int,
    title: str,
    expr: str,
    prometheus_uid: str,
    grid_pos: Dict[str, int],
    unit: str = "none",
    thresholds: Optional[List[Dict[str, Any]]] = None,
) -> Dict[str, Any]:
    """
    Build a Grafana 'stat' panel for a single PromQL expression.
    """
    if thresholds is None:
        thresholds = [
            {"color": "red", "value": None},
            {"color": "green", "value": 1},
        ]

    panel: Dict[str, Any] = {
        "id": panel_id,
        "type": "stat",
        "title": title,
        "gridPos": grid_pos,
        "datasource": {"type": "prometheus", "uid": prometheus_uid},
        "pluginVersion": "10.0.0",
        "targets": [
            {
                "refId": "A",
                "editorMode": "code",
                "expr": expr,
                "range": True,
                "datasource": {"type": "prometheus", "uid": prometheus_uid},
            }
        ],
        "options": {
            "reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": False},
            "orientation": "auto",
            "textMode": "auto",
            "colorMode": "value",
            "graphMode": "none",
            "justifyMode": "auto",
            "wideLayout": True,
        },
        "fieldConfig": {
            "defaults": {
                "unit": unit,
                "mappings": [],
                "thresholds": {"mode": "absolute", "steps": thresholds},
            },
            "overrides": [],
        },
    }
    return panel


def _status_panel(panel_id: int, cluster_name: str, prometheus_uid: str, grid_pos: Dict[str, int]) -> Dict[str, Any]:
    """
    Build a status stat panel: Up if sum(up) > 0 else Down.
    """
    panel = _stat_panel(
        panel_id=panel_id,
        title=f"{cluster_name}: Status",
        expr="sum(up)",
        prometheus_uid=prometheus_uid,
        grid_pos=grid_pos,
        unit="none",
        thresholds=[
            {"color": "red", "value": None},
            {"color": "green", "value": 1},
        ],
    )
    # Add value mappings: 0 -> Down, >0 -> Up using thresholds + text override via mappings
    panel["fieldConfig"]["defaults"]["mappings"] = [
        {"type": "special", "options": {"match": "null", "result": {"index": 0, "text": "Down"}}},
    ]
    return panel


def _pods_panel(panel_id: int, cluster_name: str, prometheus_uid: str, grid_pos: Dict[str, int]) -> Dict[str, Any]:
    """
    Build a pods stat panel. Default to kube_pod_info; users can customize if needed.
    """
    expr = "sum(kube_pod_info)"
    return _stat_panel(
        panel_id=panel_id,
        title=f"{cluster_name}: Pods",
        expr=expr,
        prometheus_uid=prometheus_uid,
        grid_pos=grid_pos,
        unit="none",
        thresholds=[
            {"color": "green", "value": None},
        ],
    )


def _nodes_panel(panel_id: int, cluster_name: str, prometheus_uid: str, grid_pos: Dict[str, int]) -> Dict[str, Any]:
    """
    Build a nodes stat panel. Default to count(kube_node_info).
    """
    expr = "count(kube_node_info)"
    return _stat_panel(
        panel_id=panel_id,
        title=f"{cluster_name}: Nodes",
        expr=expr,
        prometheus_uid=prometheus_uid,
        grid_pos=grid_pos,
        unit="none",
        thresholds=[
            {"color": "green", "value": None},
        ],
    )


def _link_panel(panel_id: int, cluster_name: str, url: str, grid_pos: Dict[str, int]) -> Dict[str, Any]:
    """
    Build a 'text' panel with a markdown link to the cluster's dashboard (e.g., imported 13105).
    """
    content = f"### {cluster_name} Dashboard\n\n[Open dashboard]({url})"
    panel: Dict[str, Any] = {
        "id": panel_id,
        "type": "text",
        "title": f"{cluster_name}: Link",
        "gridPos": grid_pos,
        "options": {
            "content": content,
            "mode": "markdown",
        },
        "pluginVersion": "10.0.0",
    }
    return panel


def build_overview_dashboard(
    title: str,
    clusters: List[Dict[str, Any]],
    uid: str = "multi-cluster-overview",
    refresh: str = "30s",
    time_from: str = "now-15m",
    time_to: str = "now",
) -> Dict[str, Any]:
    """
    Build the full dashboard JSON for the multi-cluster overview with live Prometheus queries.

    clusters: list of dicts with keys:
      - name: str
      - prometheus_uid: str (Grafana datasource UID for Prometheus)
      - link_url: Optional[str] (URL to cluster-specific dashboard)
      - region: Optional[str] (cluster region, static)
      - dashboard: Optional[str] (dashboard URL, static)
    """
    # Build table-like layout using stat panels (more reliable than table transformations)
    panels = []
    panel_id = 2
    y_pos = 3

    # Column widths (total = 24)
    col_cluster = 4
    col_region = 3
    col_status = 3
    col_nodes = 2
    col_pools = 2
    col_pods = 4
    col_dashboard = 4
    col_folder = 2

    # Header row
    x_pos = 0
    headers = [
        ("Cluster Name", col_cluster),
        ("Region", col_region),
        ("Status", col_status),
        ("Nodes", col_nodes),
        ("Pools", col_pools),
        ("Pods (Run/Total)", col_pods),
        ("Dashboard", col_dashboard),
        ("Folder", col_folder)
    ]

    for header_text, width in headers:
        panels.append({
            "id": panel_id,
            "type": "text",
            "title": "",
            "gridPos": {"x": x_pos, "y": y_pos, "w": width, "h": 2},
            "options": {
                "content": f"**{header_text}**",
                "mode": "markdown"
            },
            "transparent": False,
            "pluginVersion": "10.0.0"
        })
        panel_id += 1
        x_pos += width

    y_pos += 2

    # Data rows for each cluster
    for idx, c in enumerate(clusters):
        name = str(c.get("name", "")).strip()
        prom_uid = str(c.get("prometheus_uid", "")).strip()
        region = str(c.get("region", "N/A")).strip()
        dashboard_link = str(c.get("link_url", c.get("dashboard", "#"))).strip()
        folder_link = str(c.get("folder_url", "#")).strip()

        if not prom_uid:
            continue

        x_pos = 0

        # Cluster name
        panels.append({
            "id": panel_id,
            "type": "text",
            "title": "",
            "gridPos": {"x": x_pos, "y": y_pos, "w": col_cluster, "h": 3},
            "options": {
                "content": f"**{name}**",
                "mode": "markdown"
            },
            "transparent": True
        })
        panel_id += 1
        x_pos += col_cluster

        # Region (live from Prometheus node labels)
        # Query tries multiple common region label names
        panels.append({
            "id": panel_id,
            "type": "text",
            "title": "",
            "gridPos": {"x": x_pos, "y": y_pos, "w": col_region, "h": 3},
            "options": {
                "content": region or "N/A",
                "mode": "markdown"
            },
            "transparent": True
        })
        panel_id += 1
        x_pos += col_region

        # Status (live from Prometheus)
        panels.append({
            "id": panel_id,
            "type": "stat",
            "title": "",
            "gridPos": {"x": x_pos, "y": y_pos, "w": col_status, "h": 3},
            "datasource": {"type": "prometheus", "uid": prom_uid},
            "targets": [{
                "refId": "A",
                "expr": "sum(up) or vector(0)",
                "format": "time_series"
            }],
            "options": {
                "reduceOptions": {
                    "values": False,
                    "calcs": ["lastNotNull"],
                    "fields": ""
                },
                "orientation": "auto",
                "textMode": "value",
                "colorMode": "background",
                "graphMode": "none",
                "justifyMode": "auto"
            },
            "fieldConfig": {
                "defaults": {
                    "mappings": [
                        {"type": "special", "options": {"match": "null", "result": {"text": "🔴 Stopped", "color": "red"}}},
                        {"type": "special", "options": {"match": "nan", "result": {"text": "🔴 Stopped", "color": "red"}}},
                        {"type": "value", "options": {"0": {"text": "🔴 Stopped"}}},
                        {"type": "range", "options": {"from": 1, "to": 999999, "result": {"text": "✅ Running"}}}
                    ],
                    "thresholds": {
                        "mode": "absolute",
                        "steps": [
                            {"color": "red", "value": None},
                            {"color": "green", "value": 1}
                        ]
                    },
                    "unit": "none",
                    "noValue": "🔴 Stopped"
                },
                "overrides": []
            },
            "transparent": True,
            "pluginVersion": "10.0.0"
        })
        panel_id += 1
        x_pos += col_status

        # Nodes (live from Prometheus)
        panels.append({
            "id": panel_id,
            "type": "stat",
            "title": "",
            "gridPos": {"x": x_pos, "y": y_pos, "w": col_nodes, "h": 3},
            "datasource": {"type": "prometheus", "uid": prom_uid},
            "targets": [{
                "refId": "A",
                "expr": "count(kube_node_info) or vector(0)",
                "format": "time_series"
            }],
            "options": {
                "reduceOptions": {
                    "values": False,
                    "calcs": ["lastNotNull"],
                    "fields": ""
                },
                "textMode": "value",
                "colorMode": "none",
                "graphMode": "none"
            },
            "fieldConfig": {
                "defaults": {
                    "thresholds": {
                        "mode": "absolute",
                        "steps": [{"color": "text", "value": None}]
                    },
                    "unit": "none",
                    "noValue": "0"
                },
                "overrides": []
            },
            "transparent": True,
            "pluginVersion": "10.0.0"
        })
        panel_id += 1
        x_pos += col_nodes

        # Pools (live from Prometheus)
        panels.append({
            "id": panel_id,
            "type": "stat",
            "title": "",
            "gridPos": {"x": x_pos, "y": y_pos, "w": col_pools, "h": 3},
            "datasource": {"type": "prometheus", "uid": prom_uid},
            "targets": [{
                "refId": "A",
                "expr": "count(count by (label_agentpool) (kube_node_labels)) or vector(0)",
                "format": "time_series"
            }],
            "options": {
                "reduceOptions": {
                    "values": False,
                    "calcs": ["lastNotNull"],
                    "fields": ""
                },
                "textMode": "value",
                "colorMode": "none",
                "graphMode": "none"
            },
            "fieldConfig": {
                "defaults": {
                    "thresholds": {
                        "mode": "absolute",
                        "steps": [{"color": "text", "value": None}]
                    },
                    "unit": "none",
                    "noValue": "0"
                },
                "overrides": []
            },
            "transparent": True,
            "pluginVersion": "10.0.0"
        })
        panel_id += 1
        x_pos += col_pools

        # Pods Running (live from Prometheus)
        panels.append({
            "id": panel_id,
            "type": "stat",
            "title": "",
            "gridPos": {"x": x_pos, "y": y_pos, "w": col_pods // 2, "h": 3},
            "datasource": {"type": "prometheus", "uid": prom_uid},
            "targets": [{
                "refId": "A",
                "expr": 'count(kube_pod_status_phase{phase="Running"}) or vector(0)',
                "format": "time_series",
                "legendFormat": "Running"
            }],
            "options": {
                "reduceOptions": {
                    "values": False,
                    "calcs": ["lastNotNull"],
                    "fields": ""
                },
                "textMode": "value_and_name",
                "colorMode": "none",
                "graphMode": "none"
            },
            "fieldConfig": {
                "defaults": {
                    "thresholds": {
                        "mode": "absolute",
                        "steps": [{"color": "green", "value": None}]
                    },
                    "unit": "none",
                    "noValue": "0"
                },
                "overrides": []
            },
            "transparent": True,
            "pluginVersion": "10.0.0"
        })
        panel_id += 1
        x_pos += col_pods // 2

        # Pods Total (live from Prometheus)
        panels.append({
            "id": panel_id,
            "type": "stat",
            "title": "",
            "gridPos": {"x": x_pos, "y": y_pos, "w": col_pods // 2, "h": 3},
            "datasource": {"type": "prometheus", "uid": prom_uid},
            "targets": [{
                "refId": "A",
                "expr": "count(kube_pod_info) or vector(0)",
                "format": "time_series",
                "legendFormat": "Total"
            }],
            "options": {
                "reduceOptions": {
                    "values": False,
                    "calcs": ["lastNotNull"],
                    "fields": ""
                },
                "textMode": "value_and_name",
                "colorMode": "none",
                "graphMode": "none"
            },
            "fieldConfig": {
                "defaults": {
                    "thresholds": {
                        "mode": "absolute",
                        "steps": [{"color": "text", "value": None}]
                    },
                    "unit": "none",
                    "noValue": "0"
                },
                "overrides": []
            },
            "transparent": True,
            "pluginVersion": "10.0.0"
        })
        panel_id += 1
        x_pos += col_pods // 2

        # Dashboard link
        panels.append({
            "id": panel_id,
            "type": "text",
            "title": "",
            "gridPos": {"x": x_pos, "y": y_pos, "w": col_dashboard, "h": 3},
            "options": {
                "content": f'[📊 Open Dashboard]({dashboard_link})',
                "mode": "markdown"
            },
            "transparent": True
        })
        panel_id += 1
        x_pos += col_dashboard

        # Folder link
        panels.append({
            "id": panel_id,
            "type": "text",
            "title": "",
            "gridPos": {"x": x_pos, "y": y_pos, "w": col_folder, "h": 3},
            "options": {
                "content": f'[📁]({folder_link})',
                "mode": "markdown"
            },
            "transparent": True
        })
        panel_id += 1

        y_pos += 3

    # Add a big summary panel at the top
    summary_panel = {
        "id": 1,
        "type": "text",
        "title": "",
        "gridPos": {"x": 0, "y": 0, "w": 24, "h": 3},
        "options": {
            "content": "# 🚀 AKS Cluster Hub (Live Data)\n\nThis dashboard provides a **real-time** view of all AKS clusters with live metrics from Prometheus. Data refreshes automatically every 30 seconds.",
            "mode": "markdown",
        },
        "pluginVersion": "10.0.0",
    }

    # Insert summary panel at the beginning
    all_panels = [summary_panel] + panels

    dashboard: Dict[str, Any] = {
        "uid": uid,
        "title": title,
        "schemaVersion": 37,
        "version": 1,
        "refresh": refresh,
        "time": {"from": time_from, "to": time_to},
        "timezone": "",
        "tags": ["multi-cluster", "overview", "aks", "centralized", "live"],
        "editable": True,
        "panels": all_panels,
        "templating": {"list": []},
        "links": [],
        "annotations": {"list": []},
    }
    return dashboard