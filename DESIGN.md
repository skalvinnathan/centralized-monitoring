# Design: a standalone, self-hosted replacement for Datadog

Status: proposal, 2026-12-09. Nothing in this document is built yet. The existing scripts in this repo are the earlier prototype and are replaced by this design (see "What happens to the current repo").

## Goals

- One system that we host ourselves and that replaces Datadog: metrics, logs, traces, dashboards, monitors, uptime checks.
- Open source only. No Grafana Cloud, no paid SaaS, no enterprise licences.
- Simple to run: a small team can install it, add a system to it, and add a dashboard or alert to it without reading source code.
- Works for many Kubernetes clusters and for plain Linux or Windows machines.

## The shape: one hub, many spokes

```
 Spoke (each cluster or VM)                     Hub (one place, ours)
 ┌──────────────────────────┐                  ┌───────────────────────────────────────────┐
 │ Grafana Alloy            │   HTTPS, out-    │ Ingress+TLS ─► vmauth (one token per spoke)│
 │  • pod / file logs       │   bound only,    │      ├─► VictoriaMetrics   metrics         │
 │  • node + k8s metrics    │ ───────────────► │      ├─► Loki              logs            │
 │  • app metrics (scrape)  │   bearer token   │      └─► Tempo             traces          │
 │  • traces (OTLP, eBPF)   │                  │ Grafana ─ dashboards/ from this repo       │
 │ every record: cluster=…  │                  │ vmalert + Alertmanager ─ alerts/ from repo │
 └──────────────────────────┘                  └───────────────────────────────────────────┘
```

A spoke runs only the collector. It keeps no data and opens no inbound port. The hub stores everything, and every record carries a `cluster` label (and `host` on VMs), so one dashboard serves every system through a dropdown.

This reverses the prototype, which ran a full Prometheus, Loki and Tempo in every cluster and exposed each one through an unauthenticated ingress.

| | Prototype (pull) | This design (push) |
|---|---|---|
| Per cluster | ~10 workloads, disks, 3 public endpoints | one Helm release, no disks, no inbound endpoint |
| Grafana datasources | 4 per cluster | 3 in total |
| Dashboards | one copy per cluster | one copy, `cluster` dropdown |
| Alerts | per cluster | one place |
| Add cluster N+1 | 4 charts, DNS, TLS, pipeline run | one install with a name and a token |

## Components

All versions are the current stable releases as checked on 2026-12-09.

| Role | Choice | Version | Licence | Why this one |
|---|---|---|---|---|
| Collector | Grafana Alloy, via the `k8s-monitoring` Helm chart on Kubernetes and a `config.alloy` file on VMs | Alloy 1.22, chart 4.6.3 | Apache-2.0 | One agent for logs, metrics and traces |
| Metrics store | VictoriaMetrics single node | 1.158 | Apache-2.0 | One binary, one disk, accepts Prometheus remote write, runs standard dashboards |
| Log store | Loki, single-binary mode | 3.7.11 | AGPL-3.0 | Native Grafana support, fits up to about 20 GB of logs a day on one node |
| Trace store | Tempo, single-binary mode | 3.1.1 | AGPL-3.0 | No Kafka in this mode; generates request-rate, error and latency metrics from traces |
| UI | Grafana OSS | 13.4 | AGPL-3.0 | Dashboards plus the free Drilldown apps for logs, metrics and traces |
| Ingest auth | vmauth | 1.158 | Apache-2.0 | One bearer token per spoke, routes by path, revoke by deleting a block |
| TLS edge | The hub cluster's ingress controller with cert-manager | | Apache-2.0 | Automatic certificates; no extra component on Kubernetes |
| Alert rules | vmalert (metrics), Loki ruler (logs) | | Apache-2.0 / AGPL-3.0 | Plain Prometheus-format rule files; community rule packs load unchanged |
| Alert routing | Alertmanager | 0.35 | Apache-2.0 | Grouping, silences, quiet hours, Teams / Slack / email / webhook |
| Uptime checks | Alloy's built-in blackbox exporter | | Apache-2.0 | HTTP, TCP, DNS, certificate expiry; run from every spoke for multi-location |
| Dead-man's switch | Healthchecks, on a machine that is not the hub | 5.0 | BSD-3 | Tells us when the hub itself is down |

AGPL-3.0 places no obligations on running these unmodified for internal use. This is general knowledge, not legal advice.

### Decisions and their trade-offs

- **VictoriaMetrics over Prometheus, Mimir and Thanos.** Prometheus alone has weak long retention; Mimir and Thanos need object storage and several components. The cost: VictoriaMetrics does not store exemplars, so "click a latency spike, open that exact trace" becomes a link that opens a trace search for the same service and time window. Downsampling and multiple retention periods are enterprise features; we use one retention period.
- **Loki over VictoriaLogs.** VictoriaLogs is simpler to run and cheaper, but uses its own query language and loses Grafana's Logs Drilldown and built-in trace-to-logs links. Both accept the same push protocol, so switching later is a URL change. Switch if logs stay above about 20 GB a day.
- **Rule files over Grafana-managed alerts.** Rule files live in Git, reuse upstream packs as-is, and keep alerting alive when the Grafana UI is down. The cost: two small extra processes, and alerts that combine a metric and a log query in one rule are not possible.
- **Not used, because they are Grafana Cloud or Enterprise only:** Kubernetes Monitoring app, Application Observability, Synthetic Monitoring, SLO app, Fleet Management for Alloy, per-team datasource permissions, SAML. Grafana OnCall OSS was archived in 2026 and is not used.

## How data gets in

### Kubernetes spoke

One shared values file plus a two-line file per cluster:

```bash
helm upgrade --install k8s-monitoring k8s-monitoring \
  --repo https://grafana.github.io/helm-charts --version 4.6.3 \
  -n monitoring --create-namespace \
  -f collectors/k8s/common.yaml -f collectors/k8s/clusters/<name>.yaml
```

`clusters/<name>.yaml` contains only `cluster: {name: <name>}`. A secret `hub-push` holds that cluster's token (keys `token` and `tenantId`; the chart reads both).

What `common.yaml` turns on:

| Signal | How it is collected | App changes needed |
|---|---|---|
| Pod logs | DaemonSet reads `/var/log/pods` on each node | none |
| Kubernetes events | one Alloy instance watches the API | none |
| Cluster and node metrics | kubelet, cAdvisor, kube-state-metrics, node-exporter | none |
| App metrics | pods annotated `k8s.grafana.com/scrape: "true"` and `k8s.grafana.com/metrics.portNumber` | two annotations |
| Traces, no code | Beyla (eBPF) DaemonSet | none; needs kernel 5.17+ on nodes for cross-service linking |
| Traces, deep | OTLP receiver in the cluster; OpenTelemetry Operator injects the Java / Node / Python / .NET agent | one pod annotation |

The proposed `common.yaml` was rendered against chart 4.6.3 without errors. It has not been run on a live cluster.

### VM spoke

Install the Alloy package and drop in `collectors/vm/config.alloy`: host metrics from the built-in exporter, log files and journald (Windows event log on Windows), an OTLP receiver for local apps, all pushed to the hub with `cluster` and `host` labels. Roll out with Ansible or any config tool.

### Where to change collection

| I want to… | Edit |
|---|---|
| Parse, redact or drop log lines | `podLogsViaLoki.extraLogProcessingStages` in `common.yaml` |
| Skip or limit namespaces for logs | `podLogsViaLoki.excludeNamespaces` / `namespaces` |
| Scrape a new app | annotate its pods |
| Drop a noisy metric | `destinations.metrics.metricProcessingRules` |
| Turn on deep traces for a service | add the injection annotation to its pods |
| Add an uptime check | the target list in `collectors/k8s/probes.yaml` |

The chart ignores misspelled keys silently. Every change is checked with `helm template` in CI before rollout.

## The hub

### Front door

One hostname for ingest, one for the UI. vmauth checks the bearer token and routes by path:

| Path | Goes to |
|---|---|
| `/api/v1/write` | VictoriaMetrics |
| `/loki/api/v1/push`, `/otlp/v1/logs` | Loki |
| `/otlp/v1/traces` | Tempo (OTLP over HTTP) |
| `grafana.<domain>` | Grafana, login through Keycloak (generic OAuth, roles from a group claim) |

Each spoke has its own token. Removing a spoke's block from `hub/vmauth/auth.yml` revokes it.

### Where the hub runs

**Decided (2026-12-10): the hub runs on Kubernetes**, installed with Helm into namespace `observability` by `bin/hub-up.sh`. Fixed names, ports and paths are in [docs/interfaces.md](docs/interfaces.md).

- Prerequisites on the hub cluster: an ingress controller (Traefik or the AKS application routing add-on; ingress-nginx was retired in March 2026), cert-manager with a ClusterIssuer, and a default StorageClass.
- Size for about 10 clusters: roughly 8 vCPU and 32 GB RAM across the hub workloads, and 0.5–1 TB of disk. This is an estimate, to be corrected after a day of real data.
- Storage starts on persistent volumes. Loki can move to Azure Blob with one overlay file when logs outgrow a single disk.
- Charts for Loki, Tempo and Grafana now come from `https://grafana-community.github.io/helm-charts`.

### Retention and backups

| Data | Retention | Backup |
|---|---|---|
| Metrics | 90 days | `vmbackup` snapshot, incremental, copied off the host |
| Logs | 30 days | volume snapshot (object-store versioning once on object storage) |
| Traces | 7 days | none |
| Grafana | — | dashboards, datasources and alerts are files in this repo; SQLite file backed up for users and preferences |

## Dashboards

Grafana loads every JSON file under `dashboards/` through file provisioning. **Adding a built-in dashboard is: drop the JSON file into `dashboards/<folder>/` and merge.** No list to edit, no script to run.

Rules for a dashboard in this repo:
- a `datasource` variable, never a hardcoded datasource;
- a `cluster` variable, so one copy serves every system;
- a stable `uid`;
- for third-party dashboards, the grafana.com ID and revision recorded in `dashboards/SOURCES.md`.

First set:

| Folder | Dashboard | Source |
|---|---|---|
| Kubernetes | Global, Namespaces, Nodes, Pods | dotdc "Kubernetes Views", IDs 15757–15760 |
| Hosts | Node Exporter Full | ID 1860 |
| Logs | Logs by cluster / namespace / pod with search | ours |
| Services | Service overview: rate, errors, latency, with links to traces and logs | ours, on Tempo span metrics |
| Hub | Hub health and per-spoke ingest | ours, plus vmauth ID 21394 |

Of the prototype's dashboards, only 15760 is still maintained. 6417 and 15196 use panel types removed in Grafana 12 and are dropped.

## Monitors and paging

- Rules are YAML files under `alerts/`. vmalert evaluates metric rules, Loki's ruler evaluates log rules, both send to one Alertmanager.
- The starter pack is about 25 rules: hub ingest stopped, hub disk filling, a spoke went silent, node disk / memory / CPU, node not ready, crash-looping pods, unavailable deployments, failed jobs, HTTP 5xx ratio and latency, certificate expiry, uptime check failing, log error spike.
- Routing: warnings to a Teams or Slack channel in working hours; criticals to the on-call path at any hour.
- Paging, in two steps:
  1. **Now:** push notifications through self-hosted ntfy. No rotation, no acknowledgement.
  2. **When a rota is needed:** GoAlert (Apache-2.0, one binary plus Postgres) for schedules, escalation and acknowledgement. Making a phone ring by SMS or voice needs a carrier account (for example Twilio), billed per message. That is a usage bill, not a licence, and cannot be avoided.
- A rule that always fires pings Healthchecks on a separate machine every minute. If the pings stop, Healthchecks alerts us that the hub is down.

## Datadog feature map

| Datadog | Here | Phase |
|---|---|---|
| Infrastructure and container metrics | Alloy → VictoriaMetrics, dotdc dashboards | 1 |
| Logs | Alloy → Loki, Logs Drilldown | 1 |
| Dashboards | Grafana, files in `dashboards/` | 1 |
| Monitors | rule files, vmalert, Alertmanager | 1 |
| Uptime checks | Alloy blackbox from each spoke | 2 |
| Azure resource metrics | Grafana's Azure Monitor datasource, queried in place | 2 |
| APM, service map, trace search | Beyla + OTLP → Tempo, Traces Drilldown, our Service overview | 3 |
| Trace ↔ logs | Tempo and Loki datasource links; apps log `trace_id` | 3 |
| SLOs | Sloth generates rule files | 3 |
| Database metrics | Alloy's Postgres / MySQL / Redis / MongoDB / MSSQL exporters | 3 |
| On-call rota | GoAlert | 3 |
| Error tracking with issue grouping | GlitchTip (MIT) | 4 |
| Profiling | Pyroscope + Alloy eBPF | 4 |
| Browser monitoring (RUM) | Faro SDK → Alloy | 4 |
| Scripted browser / API checks | k6 as a scheduled job | 4 |

Known gaps with no open-source equivalent: session replay viewer, seasonal anomaly and forecast monitors, query-level database insight with a UI, a service catalog, automatic faulty-deployment detection.

## What happens to the current repo

| Today | Fate | Reason |
|---|---|---|
| `install-monitoring-stack.sh` (863 lines) | replaced by `collectors/k8s/common.yaml` | pins chart versions one or more majors old; Tempo settings are ignored by the chart; points Alloy at a Prometheus service name that does not exist; exposes stores with no auth or TLS |
| `scripts/provision_grafana.py` and `scripts/lib/*` | deleted | exists to manage N datasources and N dashboard copies, which the hub removes; forces logs panels onto Prometheus; prints passwords in dry-run |
| `scripts/provision.sh`, `scripts/provision-additive.sh` | deleted | duplicate, diverging entry points |
| `grafana-provision.yml`, `azure-pipelines.yml` | replaced by a small CI job that renders and lints | the workflow file never ran from the repo root |
| `config/clusters.yaml` | replaced by `collectors/k8s/clusters/<name>.yaml` | the hub needs no list of clusters |
| `dashboards/6417.json`, `15196.json` | deleted | removed panel types, dead metric names |
| `dashboards/15760.json` | refreshed and kept | maintained |
| the three Markdown guides | rewritten as one README plus short runbooks | they describe flags and auth types the code rejects |

Target layout:

```
hub/            Helm values and settings for vmauth, VictoriaMetrics, Loki, Tempo, Grafana, vmalert, Alertmanager
collectors/k8s/ common.yaml, clusters/<name>.yaml, probes.yaml
collectors/vm/  config.alloy for Linux and Windows
dashboards/     JSON files, loaded as-is
alerts/         rule files and Alertmanager routing
docs/           add a system, add a dashboard, add an alert, backup and restore
```

## Phases

| Phase | Outcome | Done when |
|---|---|---|
| 1. Hub and first spoke | Hub running; one cluster and one VM pushing metrics and logs; Kubernetes, host and logs dashboards; starter alerts to a chat channel; dead-man's switch | a pod's logs and metrics from the test cluster are visible in Grafana under its `cluster` value, and stopping the spoke raises the "spoke silent" alert |
| 2. All systems | every cluster and VM on the hub; old per-cluster stacks removed; uptime checks; Azure metrics; backups tested by a restore | Datadog infrastructure and log views are no longer opened |
| 3. Applications | traces, service map, service overview, SLOs, database metrics, on-call rota | one service has end-to-end traces linked to its logs |
| 4. Extras | error tracking, profiling, browser monitoring, scripted checks | as needed |

## Not yet verified

- Nothing here has run on a live cluster or host; configs are checked by rendering and static validation only.
- vmauth routing with a path prefix drop plus a query argument, and gRPC through vmauth (the design uses OTLP over HTTP to avoid it).
- The kernel version of the current AKS node pools (cross-service trace linking with Beyla needs 5.17+).
- The Keycloak login block, taken from the docs.
- Disk sizing; to be measured after the first day of real ingest.
