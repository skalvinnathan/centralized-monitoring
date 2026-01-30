#!/usr/bin/env python3
# -*- coding: utf-8 -*-

"""
Grafana HTTP API client for idempotent provisioning:
- Health checks
- Folders (ensure by title)
- Data sources (upsert by name)
- Dashboards (import or upsert)
"""

from __future__ import annotations

import json
import logging
from typing import Any, Dict, List, Optional, Tuple

import requests


logger = logging.getLogger(__name__)
logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")


class GrafanaClient:
    """
    Lightweight client for Grafana API.

    Minimal endpoints covered:
      - GET  /api/health
      - GET  /api/search
      - GET  /api/folders/:uid, POST /api/folders
      - GET  /api/datasources
      - POST /api/datasources, PUT /api/datasources/:id
      - POST /api/dashboards/db (upsert JSON dashboards)
      - POST /api/dashboards/import (import JSON w/ inputs)
      - GET  /api/dashboards/uid/:uid
    """

    def __init__(
        self,
        base_url: str,
        username: Optional[str] = None,
        password: Optional[str] = None,
        token: Optional[str] = None,
        tls_skip_verify: bool = False,
        timeout: int = 30,
    ) -> None:
        if base_url.endswith("/"):
            base_url = base_url[:-1]
        self.base_url = base_url
        self.timeout = timeout
        self.verify = not tls_skip_verify

        self.session = requests.Session()
        self.session.headers.update({"Content-Type": "application/json"})
        if token:
            # Bearer token auth (Grafana API keys)
            self.session.headers.update({"Authorization": f"Bearer {token}"})
        elif username is not None and password is not None:
            # Basic auth
            self.session.auth = (username, password)

    # -------------------------------
    # Low-level request helper
    # -------------------------------
    def _request(
        self,
        method: str,
        path: str,
        params: Optional[Dict[str, Any]] = None,
        json_body: Optional[Dict[str, Any]] = None,
        expected: Tuple[int, ...] = (200,),
    ) -> requests.Response:
        url = f"{self.base_url}{path}"
        resp = self.session.request(
            method=method.upper(),
            url=url,
            params=params,
            json=json_body,
            timeout=self.timeout,
            verify=self.verify,
        )
        if resp.status_code not in expected:
            content = resp.text
            logger.error("Grafana API %s %s failed [%s]: %s", method, path, resp.status_code, content[:500])
            resp.raise_for_status()
        return resp

    # -------------------------------
    # Health
    # -------------------------------
    def health(self) -> Dict[str, Any]:
        resp = self._request("GET", "/api/health")
        return resp.json()

    # -------------------------------
    # Search
    # -------------------------------
    def search(self, query: str, type_: Optional[str] = None, limit: int = 500) -> List[Dict[str, Any]]:
        params = {"query": query, "limit": limit}
        if type_:
            params["type"] = type_
        resp = self._request("GET", "/api/search", params=params)
        return resp.json()

    # -------------------------------
    # Folders
    # -------------------------------
    def find_folder_by_title(self, title: str) -> Optional[Dict[str, Any]]:
        results = self.search(query=title, type_="dash-folder")
        for item in results:
            # item keys: id, uid, title, type, url, ...
            if item.get("title") == title and item.get("type") == "dash-folder":
                # Fetch full folder to get id/uid consistently
                uid = item.get("uid")
                try:
                    folder = self.get_folder_by_uid(uid) if uid else None
                    if folder:
                        return folder
                except requests.HTTPError:
                    # fallback to search item
                    return item
        return None

    def get_folder_by_uid(self, uid: str) -> Dict[str, Any]:
        resp = self._request("GET", f"/api/folders/{uid}")
        return resp.json()

    def ensure_folder(self, title: str) -> Dict[str, Any]:
        """
        Ensure a folder exists by title. Create if missing.
        Returns folder JSON with id, uid, title.
        """
        existing = self.find_folder_by_title(title)
        if existing:
            # GET by uid returns: { id, uid, title, url, hasAcl, canSave, canEdit, canAdmin, createdBy, created, updatedBy, updated, version }
            return existing

        # Create
        payload = {"title": title}
        resp = self._request("POST", "/api/folders", json_body=payload, expected=(200,))
        folder = resp.json()
        return folder

    # -------------------------------
    # Data sources
    # -------------------------------
    def list_datasources(self) -> List[Dict[str, Any]]:
        resp = self._request("GET", "/api/datasources")
        return resp.json()

    def get_datasource_by_name(self, name: str) -> Optional[Dict[str, Any]]:
        for ds in self.list_datasources():
            if ds.get("name") == name:
                return ds
        return None

    def upsert_datasource(self, payload: Dict[str, Any]) -> Dict[str, Any]:
        """
        Create or update a data source by name. Payload must be a valid Grafana DS definition.
        If a DS with same name exists, PUT to /api/datasources/:id, otherwise POST /api/datasources.

        Note: Grafana expects:
          - name (str)
          - type ('prometheus' | 'loki' | 'tempo' | ...)
          - access ('proxy' usually)
          - url (str)
          - basicAuth (bool), basicAuthUser, basicAuthPassword
          - jsonData (dict), secureJsonData (dict)
        """
        if "name" not in payload:
            raise ValueError("Datasource payload must include 'name'")
        name = payload["name"]

        existing = self.get_datasource_by_name(name)
        if existing:
            ds_id = existing.get("id")
            resp = self._request("PUT", f"/api/datasources/{ds_id}", json_body=payload, expected=(200,))
            return resp.json()
        else:
            resp = self._request("POST", "/api/datasources", json_body=payload, expected=(200,))
            return resp.json()

    # -------------------------------
    # Dashboards
    # -------------------------------
    def get_dashboard_by_uid(self, uid: str) -> Dict[str, Any]:
        resp = self._request("GET", f"/api/dashboards/uid/{uid}")
        return resp.json()

    def upsert_dashboard(self, dashboard_json: Dict[str, Any], folder_id: Optional[int], overwrite: bool = True, message: Optional[str] = None) -> Dict[str, Any]:
        """
        Upsert a dashboard by posting dashboard JSON to /api/dashboards/db
        dashboard_json should include fields 'title' and ideally a stable 'uid' for idempotency.
        """
        body: Dict[str, Any] = {
            "dashboard": dashboard_json,
            "overwrite": overwrite,
        }
        if folder_id is not None:
            body["folderId"] = folder_id
        if message:
            body["message"] = message

        resp = self._request("POST", "/api/dashboards/db", json_body=body, expected=(200,))
        return resp.json()

    def import_dashboard(self, dashboard_json: Dict[str, Any], folder_id: Optional[int], inputs: Optional[List[Dict[str, Any]]] = None, overwrite: bool = True) -> Dict[str, Any]:
        """
        Import a dashboard using /api/dashboards/import, which supports 'inputs' mapping for data source variables.
        """
        body: Dict[str, Any] = {
            "dashboard": dashboard_json,
            "overwrite": overwrite,
        }
        if folder_id is not None:
            body["folderId"] = folder_id
        if inputs:
            body["inputs"] = inputs

        resp = self._request("POST", "/api/dashboards/import", json_body=body, expected=(200,))
        return resp.json()

    # -------------------------------
    # Helpers for common DS payloads
    # -------------------------------
    @staticmethod
    def build_prometheus_payload(
        name: str,
        url: str,
        auth_type: str = "none",
        username: str = "",
        password: str = "",
        token: str = "",
        tls_skip_verify: bool = False,
    ) -> Dict[str, Any]:
        """
        Construct a Prometheus datasource payload.
        """
        # Enforce "<CLUSTER_NAME>-Prometheus" naming convention
        if not name.endswith("-Prometheus"):
            name = f"{name.split('-')[0]}-Prometheus"
        json_data: Dict[str, Any] = {
            "httpMethod": "POST",
            "timeInterval": "15s",
            "tlsSkipVerify": bool(tls_skip_verify),
        }
        secure_json: Dict[str, Any] = {}
        payload: Dict[str, Any] = {
            "name": name,
            "type": "prometheus",
            "access": "proxy",
            "url": url,
            "basicAuth": False,
            "jsonData": json_data,
            "secureJsonData": secure_json,
        }

        if auth_type == "basic":
            payload["basicAuth"] = True
            payload["basicAuthUser"] = username or ""
            payload["basicAuthPassword"] = password or ""
        elif auth_type == "bearer":
            # For bearer tokens, Grafana expects secureJsonData["httpHeaderValue1"] with Authorization header,
            # or using jsonData["oauthPassThru"] for proxied auth. Here we set Authorization header via secureJsonData.
            payload["jsonData"]["httpHeaderName1"] = "Authorization"
            payload["secureJsonData"]["httpHeaderValue1"] = f"Bearer {token}"

        return payload

    @staticmethod
    def build_loki_payload(
        name: str,
        url: str,
        auth_type: str = "none",
        username: str = "",
        password: str = "",
        token: str = "",
        tls_skip_verify: bool = False,
    ) -> Dict[str, Any]:
        # Enforce "<CLUSTER_NAME>-Loki" naming convention
        if not name.endswith("-Loki"):
            name = f"{name.split('-')[0]}-Loki"
        json_data: Dict[str, Any] = {
            "tlsSkipVerify": bool(tls_skip_verify),
        }
        payload: Dict[str, Any] = {
            "name": name,
            "type": "loki",
            "access": "proxy",
            "url": url,
            "basicAuth": False,
            "jsonData": json_data,
            "secureJsonData": {},
        }
        if auth_type == "basic":
            payload["basicAuth"] = True
            payload["basicAuthUser"] = username or ""
            payload["basicAuthPassword"] = password or ""
        elif auth_type == "bearer":
            payload["jsonData"]["httpHeaderName1"] = "Authorization"
            payload["secureJsonData"]["httpHeaderValue1"] = f"Bearer {token}"
        return payload

    @staticmethod
    def build_tempo_payload(
        name: str,
        url: str,
        auth_type: str = "none",
        username: str = "",
        password: str = "",
        token: str = "",
        tls_skip_verify: bool = False,
    ) -> Dict[str, Any]:
        # Enforce "<CLUSTER_NAME>-Tempo" naming convention
        if not name.endswith("-Tempo"):
            name = f"{name.split('-')[0]}-Tempo"
        json_data: Dict[str, Any] = {
            "tlsSkipVerify": bool(tls_skip_verify),
            "httpMethod": "GET",
        }
        payload: Dict[str, Any] = {
            "name": name,
            "type": "tempo",
            "access": "proxy",
            "url": url,
            "basicAuth": False,
            "jsonData": json_data,
            "secureJsonData": {},
        }
        if auth_type == "basic":
            payload["basicAuth"] = True
            payload["basicAuthUser"] = username or ""
            payload["basicAuthPassword"] = password or ""
        elif auth_type == "bearer":
            payload["jsonData"]["httpHeaderName1"] = "Authorization"
            payload["secureJsonData"]["httpHeaderValue1"] = f"Bearer {token}"
        return payload

    @staticmethod
    def build_alertmanager_payload(
        name: str,
        url: str,
        auth_type: str = "none",
        username: str = "",
        password: str = "",
        token: str = "",
        tls_skip_verify: bool = False,
    ) -> Dict[str, Any]:
        # Enforce "<CLUSTER_NAME>-Alertmanager" naming convention
        if not name.endswith("-Alertmanager"):
            name = f"{name}-Alertmanager"
        json_data: Dict[str, Any] = {
            "tlsSkipVerify": bool(tls_skip_verify),
            "httpMethod": "GET",
            "handleGrafanaManagedAlerts": False,
            "implementation": "prometheus",
        }
        payload: Dict[str, Any] = {
            "name": name,
            "type": "alertmanager",
            "access": "proxy",
            "url": url,
            "basicAuth": False,
            "jsonData": json_data,
            "secureJsonData": {},
        }
        if auth_type == "basic":
            payload["basicAuth"] = True
            payload["basicAuthUser"] = username or ""
            payload["basicAuthPassword"] = password or ""
        elif auth_type == "bearer":
            payload["jsonData"]["httpHeaderName1"] = "Authorization"
            payload["secureJsonData"]["httpHeaderValue1"] = f"Bearer {token}"
        return payload


# Convenience: resolve folder id from folder json that may come from search or folder get
def folder_id_from(folder: Dict[str, Any]) -> Optional[int]:
    """
    Attempt to extract numeric folderId from folder JSON. Search results return 'id',
    /api/folders/:uid returns 'id'.
    """
    if folder is None:
        return None
    if "id" in folder and isinstance(folder["id"], int):
        return folder["id"]
    # Some search items might include "id" as numeric; fallback None otherwise
    return None