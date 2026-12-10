# Collectors (spokes)

Each system we monitor runs Grafana Alloy, which pushes metrics, logs and traces to the hub over HTTPS with its own bearer token. A spoke keeps no data and opens no inbound port. Names and paths are fixed in `docs/interfaces.md`.

## Files

| File | What it does |
|---|---|
| `k8s/common.yaml` | Values for the `k8s-monitoring` Helm chart 4.6.3, shared by every cluster: the three hub destinations, cluster and node metrics, Kubernetes events, pod logs, annotation-based app scraping, the in-cluster OTLP receiver, Alloy's own metrics, resources. |
| `k8s/hub.yaml` | The hub's ingest URLs. The only place `INGEST_HOST` is written. Set it once per installation. |
| `k8s/clusters/<name>.yaml` | One per cluster: `cluster.name`. `example.yaml` is the template. |
| `k8s/platform-aks.yaml` | AKS only: the pod annotation AKS needs for API server access. Added by `--platform aks`. |
| `k8s/traces-ebpf.yaml` | Opt-in. Beyla eBPF traces and request metrics with no code change. Privileged DaemonSet. |
| `k8s/probes.yaml` | Opt-in. Uptime checks (HTTP, TCP, TLS certificate expiry) from this cluster, labelled `probe_location`. |
| `k8s/log-tuning.yaml` | Opt-in examples: drop health checks, mask passwords and tokens, JSON level, Java stack traces, skip namespaces. |
| `vm/linux/config.alloy`, `vm/windows/config.alloy` | Alloy on plain machines. Install steps in `vm/README.md`. |
| `../bin/spoke-install.sh` | Installs or upgrades the chart on the current cluster. `--dry-run` renders only. |
| `../bin/spoke-uninstall.sh` | Removes it. |

Values are layered: `common.yaml`, `hub.yaml`, `platform-aks.yaml` (if `--platform aks`), `clusters/<name>.yaml`, then any `-f` files. Later files win. Lists and multi-line strings are replaced, not merged.

## First time: point the spokes at the hub

Edit `k8s/hub.yaml` and replace `ingest.obs.example.com` with the hub's `INGEST_HOST` (from `hub/hub.env`). The install script refuses to install while the example host is still there.

## Add a Kubernetes cluster

1. On the hub: `bin/add-spoke.sh <name>`. It creates the token and prints a `kubectl create secret generic hub-push …` command.
2. Point kubectl at the new cluster and run that command. It creates namespace `monitoring` if needed and the Secret `hub-push` with keys `token` and `tenantId`.
3. Create the cluster file and commit it:
   ```bash
   printf 'cluster:\n  name: <name>\n' > collectors/k8s/clusters/<name>.yaml
   ```
4. Check what will be installed, then install:
   ```bash
   bin/spoke-install.sh <name> --dry-run | less
   bin/spoke-install.sh <name>                       # add --platform aks on AKS
   bin/spoke-install.sh <name> -f collectors/k8s/probes.yaml -f collectors/k8s/traces-ebpf.yaml   # with opt-ins
   ```
   The script shows the kube context and asks before it changes anything. `--yes` skips the question (for CI).

Upgrades are the same command. Keep the same `-f` list each time: a file you leave out is turned off.

## Add a VM

See `vm/README.md`. Same token from `bin/add-spoke.sh`, given to Alloy as `HUB_TOKEN`.

## Where to change collection

| I want to… | Edit |
|---|---|
| Parse, redact or drop log lines | `podLogsViaLoki.extraLogProcessingStages` in `k8s/common.yaml` (examples in `k8s/log-tuning.yaml`) |
| Skip or limit namespaces for logs | `podLogsViaLoki.excludeNamespaces` / `namespaces` in `k8s/common.yaml`, or in one cluster's file |
| Drop a noisy metric | `destinations.hub-metrics.metricProcessingRules` in `k8s/common.yaml` (runs before the WAL) |
| Keep a metric the allow-list drops | `clusterMetrics.<source>.metricsTuning.includeMetrics` in `k8s/common.yaml` |
| Scrape a new app | annotate its pods: `k8s.grafana.com/scrape: "true"` and `k8s.grafana.com/metrics.portNumber: "<port>"` |
| Send traces from an app | point its OpenTelemetry SDK at `http://k8s-monitoring-alloy-receiver.monitoring.svc:4318` |
| Add an uptime check | the target list in `k8s/probes.yaml` |

The chart ignores misspelled keys without an error. After every change run `bin/spoke-install.sh <name> --dry-run` and look for your change in the rendered Alloy config (the `ConfigMap`s named `k8s-monitoring-alloy-*`).

## Check that data flows

1. **Pods.** `kubectl -n monitoring get pods`: `alloy-metrics`, `alloy-logs` (one per node), `alloy-singleton`, `alloy-receiver`, `kube-state-metrics`, `node-exporter`, `alloy-operator` are Running.
2. **Alloy UI.** `kubectl -n monitoring port-forward statefulset/k8s-monitoring-alloy-metrics 12345`, then open http://127.0.0.1:12345. All components should be healthy. A red `remote.kubernetes.secret` means the Secret is missing or has the wrong keys. For logs: `kubectl -n monitoring port-forward daemonset/k8s-monitoring-alloy-logs 12345`.
3. **Alloy's own counters** (http://127.0.0.1:12345/metrics, or on the hub with `cluster="<name>"`). These should be 0 or flat:
   - `prometheus_remote_storage_samples_failed_total` (metrics rejected by the hub; 401 = wrong token)
   - `loki_write_dropped_entries_total` (log lines given up on)
   - `otelcol_exporter_send_failed_spans_total` (traces)
4. **On the hub**, in Grafana Explore, a few minutes after install:
   - `count by (job) (up{cluster="<name>"})` lists `integrations/kubernetes/kubelet`, `integrations/kubernetes/cadvisor`, `integrations/kubernetes/kube-state-metrics`, `integrations/node_exporter`, `integrations/alloy`;
   - `{cluster="<name>"}` in Loki shows pod logs, and `{cluster="<name>", job="integrations/kubernetes/eventhandler"}` shows events;
   - Tempo search `resource.cluster="<name>"` shows traces once an app sends them.

## When the hub is down

Metrics wait in the write-ahead log on `alloy-metrics` (up to 8 hours, up to 4 GiB on the node's disk) and are sent when the hub returns. Log batches are retried for about an hour each while reading pauses; lines wait in the node's log files, which the kubelet rotates, so a long outage loses the oldest lines of busy pods. Traces are retried for 5 minutes, then dropped.
