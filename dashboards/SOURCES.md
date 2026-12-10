# Dashboard sources

Vendored dashboards come from grafana.com. Dashboards we wrote are marked "ours". Downloaded 2026-12-10 (latest revision at that date).

| File | Title | grafana.com ID | Revision | Downloaded | Licence | Local changes |
|---|---|---|---|---|---|---|
| `Kubernetes/global.json` | Kubernetes / Views / Global | 15757 | 47 (updated 2026-12-07) | 2026-12-10 | Apache-2.0 (upstream repo dotdc/grafana-dashboards-kubernetes; grafana.com states none) | See "Changes to dotdc dashboards" |
| `Kubernetes/namespaces.json` | Kubernetes / Views / Namespaces | 15758 | 48 (2026-12-07) | 2026-12-10 | same | same |
| `Kubernetes/nodes.json` | Kubernetes / Views / Nodes | 15759 | 40 (2025-11-01) | 2026-12-10 | same | same |
| `Kubernetes/pods.json` | Kubernetes / Views / Pods | 15760 | 43 (2026-12-07) | 2026-12-10 | same | same |
| `Hosts/node-exporter-full.json` | Node Exporter Full | 1860 | 46 (2026-10-31) | 2026-12-10 | Apache-2.0 (upstream repo rfmoz/grafana-dashboards; grafana.com states none) | See "Changes to Node Exporter Full" |
| `Hub/vmauth.json` | VictoriaMetrics - vmauth | 21394 | 14 (2026-11-27) | 2026-12-10 | Apache-2.0 (VictoriaMetrics repo; grafana.com states none) | See "Changes to vmauth" |
| `Logs/logs-explorer.json` | Logs Explorer | ours | | | | |
| `Services/service-overview.json` | Service Overview | ours | | | | |
| `Uptime/uptime-overview.json` | Uptime Overview | ours | | | | |
| `Hub/hub-health.json` | Hub Health | ours | | | | |

Licences were read from the GitHub repository metadata, not from the dashboards themselves.

## Changes to dotdc dashboards (15757 to 15760)

- Removed `__inputs`, `__requires`, `__elements`, `id`; set `version` to 1.
- uid changed to `k8s-views-global`, `k8s-views-namespaces`, `k8s-views-nodes`, `k8s-views-pods` (upstream: `k8s_views_global`, `k8s_views_ns`, `k8s_views_nodes`, `k8s_views_pods`); the links between the four dashboards were rewritten to the new uids.
- `cluster` variable: upstream is single-select on `label_values(kube_node_info, cluster)`. Now multi-select with All (value `.*`), same query.
- Every `cluster="$cluster"` became `cluster=~"$cluster"` (queries, variable queries).
- `cluster` added to every `by (...)` and `on(...)` clause that groups by namespace, pod, node, instance, container or PVC, so that same-named pods in two clusters are not merged or joined.
- The `datasource` variable's saved default was cleared so Grafana picks the Prometheus-type datasource.

## Changes to Node Exporter Full (1860)

- Removed `__requires` and `id`; uid `node-exporter-full` (upstream `rYdddlPWk`).
- Datasource variable renamed `ds_prometheus` to `datasource`.
- New `cluster` variable (multi, All) in front of `job`: `label_values(node_uname_info, cluster)`.
- `job`, `nodename` and `node` (instance) variable queries filter by `cluster=~"$cluster"`; their saved defaults were cleared so they pick the first value. Every panel selector `job="$job"` became `cluster=~"$cluster", job="$job"`.

## Changes to vmauth (21394)

- Removed `__inputs`, `__requires`, `__elements`, `id`; uid `vmauth-victoriametrics` (upstream `nbuo5Mr4k`).
- Datasource variable renamed `ds` to `datasource`; new `cluster` variable; `cluster=~"$cluster"` added to every selector, the `job` and `instance` variable queries, and the annotation queries.

## Known gaps (checked 2026-12-10)

- Upstream queries `kube_hpa_labels` (Global, Namespaces, "Kubernetes Resource Count"), which does not exist in kube-state-metrics v2. Changed here to `kube_horizontalpodautoscaler_labels`.
- `node_cpu_core_throttles_total` only exists on hardware that exposes CPU throttling; most VMs show nothing.
- See `README.md` for the metrics that the k8s-monitoring default allow lists drop.
