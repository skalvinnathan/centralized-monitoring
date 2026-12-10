# Hub on Kubernetes

The hub stores everything the spokes send and runs Grafana and the alerting. It is six Helm releases in namespace `observability`. Names, ports and paths are fixed in [docs/interfaces.md](../docs/interfaces.md).

| Release | Chart (version) | What it is |
|---|---|---|
| `victoriametrics` | victoria-metrics-single 0.53.0 | metrics, 90 days |
| `loki` | loki 21.6.6 | logs, 30 days, log alert rules |
| `tempo` | tempo 3.2.1 | traces, 7 days, span metrics |
| `vmalert` | victoria-metrics-alert 0.55.0 | metric alert rules, plus Alertmanager (Service `alertmanager`) |
| `vmauth` | victoria-metrics-auth 0.48.0 | the ingest front door, one token per spoke |
| `grafana` | grafana 14.8.0 (Grafana 13.4.0) | UI, dashboards from `dashboards/` |

Status: rendered with `helm template` and `bin/hub-up.sh --dry-run` only. Not yet run on a live cluster.

## Files

| File | Edit it? |
|---|---|
| `hub/hub.env` (copy of `hub.env.example`) | yes: hostnames, ingress class, ClusterIssuer, disk sizes |
| `hub/spokes.txt` | through `bin/add-spoke.sh` |
| `hub/values/*.yaml` | only to change how a component runs |
| `hub/backup/vmbackup-cronjob.yaml` | to turn on metric backups |

No secret is ever written to the repo. Passwords and tokens live in Kubernetes Secrets.

## Prerequisites

- Kubernetes 1.30 or newer, `kubectl` pointed at it, `helm` 3.8+ (or 4), `openssl`.
- An ingress controller. ingress-nginx is retired; use Traefik or, on AKS, the application routing add-on.
- cert-manager with a ClusterIssuer (for example Let's Encrypt).
- A default StorageClass, or set `STORAGE_CLASS`.
- DNS records for `INGEST_HOST` and `GRAFANA_HOST` pointing at the ingress controller.
- Internet egress from Grafana to grafana.com for the Drilldown apps (Logs, Metrics, Traces). Without it set `GRAFANA_PLUGINS_OFFLINE=true`; Grafana then starts without them.

## Install

```bash
cp hub/hub.env.example hub/hub.env      # edit it
bin/hub-up.sh --dry-run --out /tmp/hub   # optional: see every manifest, no cluster needed
bin/hub-up.sh                            # asks you to confirm the kubectl context; --yes skips that
```

`bin/hub-up.sh` is safe to run again. It:

1. checks the cluster version, the IngressClass, cert-manager and the ClusterIssuer, and the StorageClass;
2. creates the namespace and these Secrets **only if they are missing**: `grafana-admin` (random password), `vmauth-tokens` (one random token per spoke), `alertmanager-secrets` (empty);
3. builds ConfigMaps from the repo: one per dashboard JSON file (label `grafana_dashboard: "1"`, folder from the directory name), `vmalert-rules` from `alerts/metrics/*.yml`, `loki-rules` from `alerts/logs/*.yml`, `alertmanager-config` from `alerts/alertmanager.yml`. Dashboards whose file was deleted are removed;
4. renders the vmauth config from `hub/spokes.txt` (see it with `bin/hub-vmauth-config.sh`);
5. runs `helm upgrade --install` for each release with pinned versions.

`--only vmauth,grafana` limits it to some releases. Grafana password:

```bash
kubectl -n observability get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d; echo
```

### Alert receivers

`alerts/alertmanager.yml` reads webhook URLs from files in `/etc/alertmanager/secrets/`, which is Secret `alertmanager-secrets`. Fill it once. The keys are the file names used in `alerts/alertmanager.yml` (today `deadman_url`, `deadman_logs_url`, `ntfy_url`, `teams_critical_url`, `teams_chat_url`); a receiver whose file is missing fails when it sends.

```bash
kubectl -n observability create secret generic alertmanager-secrets --dry-run=client -o yaml \
  --from-literal=deadman_url=https://hc.example.com/ping/... \
  --from-literal=teams_critical_url=https://... \
  --from-literal=teams_chat_url=https://... | kubectl apply -f -
kubectl -n observability rollout restart statefulset alertmanager
```

### Options in hub.env

| Setting | Effect |
|---|---|
| `LOKI_STORAGE=azure` | logs in Azure Blob; needs Secret `loki-azure-credentials` (see `values/loki-azure.yaml`) |
| `GRAFANA_KEYCLOAK=true` | Keycloak login, roles from the `groups` claim; needs Secret `grafana-oauth` (see `values/grafana-keycloak.yaml`) |
| `GRAFANA_PLUGINS_OFFLINE=true` | no plugin downloads at startup (no Drilldown apps) |

## Add a spoke

```bash
bin/add-spoke.sh aks-prod-weu-01
```

It adds the name to `hub/spokes.txt`, stores a new token in Secret `vmauth-tokens`, re-deploys vmauth, and prints what to run on the spoke: the `hub-push` Secret for a Kubernetes spoke, or `HUB_URL` and `HUB_TOKEN` for VMs. Run it again for an existing spoke to see the commands again (it reuses the token). Commit `hub/spokes.txt`.

`--print-only` touches no cluster and prints the hub-side commands instead.

vmauth sets `cluster=<spoke name>` on every metric a spoke writes, so one spoke cannot write as another. Logs and traces keep the labels the collector sets.

Revoke: delete the line from `hub/spokes.txt`, run `bin/hub-up.sh --only vmauth`, then remove the token key from the Secret (the command is printed by `add-spoke.sh`).

## Ingest endpoints

All on `https://$INGEST_HOST`, with `Authorization: Bearer <token>`:

| Path | Goes to |
|---|---|
| `/api/v1/write` | VictoriaMetrics (Prometheus remote write) |
| `/loki/api/v1/push`, `/otlp/v1/logs` | Loki |
| `/otlp/v1/traces` | Tempo, OTLP over HTTP (gRPC is not offered) |
| `/health` | no token; VictoriaMetrics health |

## Sizing

Starting points for about 10 clusters. Measure after the first day of real data and adjust.

| Component | CPU request | Memory request / limit | Disk |
|---|---|---|---|
| VictoriaMetrics | 2 | 8 / 16 GiB | `VM_STORAGE_SIZE` (200Gi) |
| Loki | 1 | 4 / 8 GiB | `LOKI_STORAGE_SIZE` (200Gi) |
| Tempo | 1 | 4 / 8 GiB | `TEMPO_STORAGE_SIZE` (100Gi) |
| Grafana | 0.2 | 0.5 / 2 GiB | `GRAFANA_STORAGE_SIZE` (10Gi) |
| vmauth (×2), vmalert, Alertmanager | small | ≤ 1 GiB each | Alertmanager 1Gi |

Rough disk rule: metrics about 1 byte per sample (1M active series at 60s for 90 days ≈ 130 GB); logs about 10% of raw volume after compression.

Cardinality guards on VictoriaMetrics: at most 3M new series an hour and 10M a day, 40 labels per series. Dropped series show in `vm_hourly_series_limit_rows_dropped_total`. Loki: 16 MB/s ingest, 50,000 streams. Tempo span metrics: 200,000 series.

## Backup

| Data | How |
|---|---|
| Metrics | `hub/backup/vmbackup-cronjob.yaml`: nightly incremental vmbackup to Azure Blob. Off until you follow the steps at the top of that file. |
| Logs | snapshot the Loki PVC with your storage's snapshot tool, or use `LOKI_STORAGE=azure` with blob versioning |
| Traces | none (7 days) |
| Grafana | dashboards and datasources are in the repo; snapshot the `grafana` PVC for users and preferences |
| Secrets | export `grafana-admin`, `vmauth-tokens`, `alertmanager-secrets` to your secret store |

Restore metrics: scale `victoriametrics` to 0, run `vmrestore -src=azblob://vm-backups/latest -storageDataPath=/storage` in a pod that mounts PVC `server-volume-victoriametrics-0`, then scale back to 1.

## Upgrade

1. Change the chart version in `bin/hub-lib.sh` and the table in `docs/interfaces.md`.
2. Read the chart's changelog for breaking value changes.
3. `bin/hub-up.sh --dry-run --out /tmp/new` and compare with the previous render.
4. `bin/hub-up.sh --only <release>`.

PVC sizes can grow only if the StorageClass allows volume expansion; StatefulSet volume templates cannot be changed in place, so resize the PVC with `kubectl edit pvc` and then delete the StatefulSet with `--cascade=orphan` before running `bin/hub-up.sh`.

## Uninstall

```bash
bin/hub-down.sh            # removes the releases; keeps PVCs, Secrets and the namespace
bin/hub-down.sh --purge    # also deletes namespace observability: all data and tokens (asks you to type the name)
```
