# Dashboards

Grafana loads every `*.json` file under this directory by file provisioning. The directory name is the Grafana folder title (`Kubernetes`, `Hosts`, `Logs`, `Services`, `Uptime`, `Hub`). Adding a built-in dashboard is: put the JSON in a folder here, run the checker, merge. No list to edit.

## The rules, in plain words

1. **A `datasource` variable.** Type `datasource`, query `prometheus` (or `loki` for a Loki-only dashboard). If the dashboard also uses Loki or Tempo, add variables named `loki` and `tempo` of the same type. Panels refer to them as `${datasource}`, `${loki}`, `${tempo}`. Never paste a real datasource UID.
2. **A `cluster` variable.** Multi-select, with "All". It filters every query (`cluster=~"$cluster"`), so one copy serves every system. For metrics use `label_values(up, cluster)` unless a narrower metric fits better. When "All" is a Loki stream selector, give it the all-value `.+`, because Loki refuses selectors that can match empty.
3. **A stable `uid`**, unique, at most 40 characters, letters, digits, `-`, `_`. Other dashboards and links depend on it, so do not change it later.
4. **No `id`, no `__inputs`, no `__requires`.** These come from "Export for sharing externally" and break file provisioning.
5. **No Angular panels** (`graph`, `singlestat`, `table-old`, `grafana-piechart-panel`, `grafana-worldmap-panel`). Grafana 12 and later cannot load them. Use `timeseries`, `stat`, `table`, `piechart`, `geomap`.
6. **Under 900 KB per file.** Dashboards ship in a ConfigMap, which is limited to 1 MiB.
7. **Third-party dashboards** get a row in `SOURCES.md`: file, grafana.com ID, revision, date, licence, local changes.

## Add a dashboard

From a running Grafana: open the dashboard, Export, JSON (leave "Export for sharing externally" off), save the file as `dashboards/<Folder>/<name>.json`.

From grafana.com: `curl -s https://grafana.com/api/dashboards/<ID>/revisions/<REV>/download > dashboards/<Folder>/<name>.json`. Find the revision at `https://grafana.com/api/dashboards/<ID>` (field `revision`).

Then fix it to match the rules (the checker lists what is missing):

```
python3 bin/check-dashboards.py
```

The script uses only the Python 3 standard library and exits non-zero with one line per problem. The top-level files 6417.json, 15196.json and 15760.json are skipped until removed. Commit when it passes, and add the `SOURCES.md` row.

## Update a vendored dashboard

1. Look up the newest revision on grafana.com and read what changed.
2. Download it to a scratch folder, not into the repo.
3. Re-apply the local changes listed for that file in `SOURCES.md` (uid, `cluster` variable and selectors, removed fields).
4. Run `python3 bin/check-dashboards.py`, update the revision and date in `SOURCES.md`, merge.

## Metrics the dashboards need

The k8s-monitoring chart ships minimal default allow lists. With them, large parts of the Kubernetes Views and Node Exporter Full dashboards show "No data". Either turn the defaults off for the node-exporter, cAdvisor and kube-state-metrics sources, or add to `metricsTuning.includeMetrics`:

- cAdvisor: `container_cpu_cfs_throttled_seconds_total`, `container_network_receive_errors_total`, `container_network_transmit_errors_total`, `machine_cpu_cores`.
- kube-state-metrics: `kube_deployment_labels`, `kube_deployment_status_replicas_unavailable`, `kube_endpoint_info`, `kube_ingress_info`, `kube_namespace_created`, `kube_namespace_labels`, `kube_networkpolicy_labels`, `kube_pod_container_status_ready`, `kube_pod_container_status_running`, `kube_pod_container_status_terminated`, `kube_pod_container_status_waiting`, `kube_pod_container_status_last_terminated_exitcode`, `kube_pod_resource_limit`, `kube_pod_resource_request`, `kube_pod_status_qos_class`, `kube_pod_status_scheduled`, `kube_secret_info`, `kube_service_info`.
- node-exporter (cluster nodes, for Nodes view): `node_boot_time_seconds`, `node_context_switches_total`, `node_disk_.*`, `node_filefd_.*`, `node_intr_total`, `node_load.*`, `node_netstat_Tcp_CurrEstab`, `node_network_.*_(errs|packets)_total`, `node_nf_conntrack_.*`, `node_time_seconds`, `node_timex_.*`, `node_uname_info` (also drives the Nodes and Node Exporter Full variables).
- Node Exporter Full on VMs: run the full node exporter without an allow list. On cluster nodes use the node-exporter integration allow list or none.

Tempo's metrics generator must add the cluster as a dimension for the Services dashboard: `k8s.cluster.name` becomes the label `k8s_cluster_name`.
