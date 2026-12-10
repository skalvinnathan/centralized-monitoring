# Centralized monitoring

A self-hosted, open-source replacement for Datadog: metrics, logs, traces, dashboards, alerts and uptime checks for many Kubernetes clusters and plain Linux or Windows machines, in one place that you run yourself.

**Status:** Phase 1 is built and checked offline (Helm renders, config and rule validation). It has not yet run on a live cluster. See [DESIGN.md](DESIGN.md) for the reasoning and the plan.

## How it works

```
 Each cluster or VM ("spoke")                 The hub (one Kubernetes namespace, "observability")
 ┌───────────────────────────┐                ┌──────────────────────────────────────────────┐
 │ Grafana Alloy             │  HTTPS, out-   │ ingress + TLS ─► vmauth (one token per spoke) │
 │  logs, metrics, traces,   │  bound only ─► │     ├─► VictoriaMetrics  metrics             │
 │  uptime probes            │  bearer token  │     ├─► Loki             logs                │
 │  every record: cluster=…  │                │     └─► Tempo            traces              │
 └───────────────────────────┘                │ Grafana · vmalert · Alertmanager             │
                                              └──────────────────────────────────────────────┘
```

Spokes keep no data and open no inbound port. Every record carries a `cluster` label, so one dashboard serves every system through a dropdown.

## Quick start

You need: `kubectl`, `helm` (v3.13+ or v4), `python3` with PyYAML, and on the hub cluster an ingress controller, cert-manager with a ClusterIssuer, and a default StorageClass.

1. **Install the hub** (on the hub cluster):
   ```bash
   cp hub/hub.env.example hub/hub.env
   ```
   Edit `hub/hub.env`: hostnames, ingress class, ClusterIssuer, disk sizes. Then:
   ```bash
   bin/hub-up.sh
   ```
2. **Point the collectors at the hub:** set the ingest hostname in `collectors/k8s/hub.yaml`.
3. **Add a cluster:** on the hub, run
   ```bash
   bin/add-spoke.sh aks-prod-weu-01
   ```
   It prints a `kubectl create secret generic hub-push …` command. Run that on the new cluster, then from this repo:
   ```bash
   bin/spoke-install.sh aks-prod-weu-01 --platform aks
   ```
4. **Add a VM:** follow [collectors/vm/README.md](collectors/vm/README.md) with the token from `bin/add-spoke.sh`.
5. Open `https://$GRAFANA_HOST`. The admin password is in Secret `grafana-admin` in namespace `observability`.

## Everyday changes

| I want to… | Do this |
|---|---|
| Add a built-in dashboard | Put the JSON file in `dashboards/<Folder>/`, run `python3 bin/check-dashboards.py`, then `bin/hub-up.sh --only grafana`. See [dashboards/README.md](dashboards/README.md). |
| Add or change an alert | Edit a file in `alerts/metrics/` or `alerts/logs/`, run `python3 bin/check-alerts.py`, then `bin/hub-up.sh --only vmalert,loki`. See [alerts/README.md](alerts/README.md). |
| Send alerts to Teams, ntfy, email | Create the keys in Secret `alertmanager-secrets`. See [hub/README.md](hub/README.md#alert-receivers). |
| Scrape a new app's metrics | Add the pod annotations `k8s.grafana.com/scrape: "true"` and `k8s.grafana.com/metrics.portNumber: "<port>"`. |
| Parse, redact or drop log lines | Edit `collectors/k8s/log-tuning.yaml` and pass it to `bin/spoke-install.sh` with `-f`. |
| Get traces without code changes | Pass `-f collectors/k8s/traces-ebpf.yaml` (needs node kernel 5.17+ to link calls across services). |
| Add uptime checks | Edit the targets in `collectors/k8s/probes.yaml` and pass it with `-f`. |
| Revoke a cluster | Delete its line in `hub/spokes.txt`, then `bin/hub-up.sh --only vmauth`. |

## Repository layout

| Path | What it is |
|---|---|
| [hub/](hub/README.md) | Helm values and settings for the hub |
| [collectors/](collectors/README.md) | Alloy settings for Kubernetes clusters and VMs |
| [dashboards/](dashboards/README.md) | Grafana dashboards, loaded as-is, one folder per Grafana folder |
| [alerts/](alerts/README.md) | Alert rules and Alertmanager routing |
| [docs/interfaces.md](docs/interfaces.md) | Fixed names, ports, labels and secrets every part relies on |
| [docs/runbooks.md](docs/runbooks.md) | What to do when each alert fires |
| `bin/` | Install, add-spoke and check scripts |
| [DESIGN.md](DESIGN.md) | Architecture, trade-offs, phases |

## Checks

```bash
bin/check-all.sh
```

This runs every offline check: shell syntax, dashboards, alert rules, and a full render of the hub and a spoke. It contacts no cluster. CI runs the same script on every pull request.

## Components

All open source. Versions are pinned in `bin/hub-lib.sh` and `bin/spoke-install.sh`, and listed in [docs/interfaces.md](docs/interfaces.md#versions-pinned-checked-2026-12-09).

Grafana Alloy, VictoriaMetrics, vmauth, vmalert, Alertmanager, Loki, Tempo, Grafana.

## License

Copyright Symphony AI. All rights reserved.
