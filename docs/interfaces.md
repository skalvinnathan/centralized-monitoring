# Interfaces

The fixed names every part of the system relies on. Change one here first, then everywhere it is used.

## Hub (Kubernetes)

- Namespace: `observability`.
- Every Helm release sets `fullnameOverride` so in-cluster names are stable:

| Service | In-cluster address | Used for |
|---|---|---|
| `victoriametrics` | `http://victoriametrics.observability.svc:8428` | metrics write (`/api/v1/write`) and PromQL query |
| `loki` | `http://loki.observability.svc:3100` | log push (`/loki/api/v1/push`, `/otlp/v1/logs`) and LogQL query |
| `tempo` | `http://tempo.observability.svc:3200` (query), `:4318` (OTLP HTTP), `:4317` (OTLP gRPC, in-cluster only) | traces |
| `vmauth` | `http://vmauth.observability.svc:8427` | the only ingest entry point from outside |
| `vmalert` | `http://vmalert.observability.svc:8880` | metric rule evaluation |
| `alertmanager` | `http://alertmanager.observability.svc:9093` | alert routing |
| `grafana` | `http://grafana.observability.svc:80` | UI |

- Public hostnames, set per installation in `hub/hub.env`:
  - `INGEST_HOST` (for example `ingest.obs.example.com`): vmauth, all spoke traffic.
  - `GRAFANA_HOST` (for example `grafana.obs.example.com`): Grafana UI.
- Ingest paths on `https://$INGEST_HOST`, all requiring `Authorization: Bearer <spoke token>`:

| Path | Backend |
|---|---|
| `/api/v1/write` | VictoriaMetrics |
| `/loki/api/v1/push` | Loki |
| `/otlp/v1/logs` | Loki |
| `/otlp/v1/traces` | Tempo (OTLP over HTTP) |
| `/health` | no token; VictoriaMetrics health, for external uptime checks |

## Spokes

- One token per spoke. The vmauth username is the spoke name, which is also its `cluster` label value.
- Spoke names: lowercase letters, digits and `-`, at most 40 characters (for example `aks-prod-weu-01`, `vm-fleet-eu`). The name `hub` is reserved: hub components carry `cluster=hub`.
- vmauth adds `cluster=<spoke name>` to every metric a spoke writes, so one spoke cannot write metrics as another. Logs and traces are not rewritten this way; they keep the label the spoke sets.
- Every metric, log and span carries `cluster=<spoke name>`. VM spokes also carry `host=<hostname>`.
- Kubernetes spokes install into namespace `monitoring`, Helm release `k8s-monitoring`, and read the token from Secret `hub-push` in that namespace (keys `token` and `tenantId`; `tenantId` is the spoke name).
- VM spokes read the token from the environment variable `HUB_TOKEN` and the base URL from `HUB_URL` (for example `https://ingest.obs.example.com`).

## Grafana

- Datasource UIDs: `vm` (type `prometheus`, pointing at VictoriaMetrics, the default datasource), `loki`, `tempo`, `alertmanager`.
- Span metrics from Tempo carry both `k8s_cluster_name` and `cluster` (from the span resource attribute `k8s.cluster.name`, which every collector sets). Service-graph series carry `k8s_cluster_name` only.
- Dashboards live in `dashboards/<Folder Name>/*.json`. The folder directory name is the Grafana folder title.
- Every dashboard in this repo has:
  - a `datasource` variable of type `datasource` (query `prometheus`), and `loki` / `tempo` variables of type datasource where it uses those;
  - a `cluster` variable (`label_values(up, cluster)` unless the dashboard needs a narrower metric), multi-select with "All";
  - a stable, unique `uid` (at most 40 characters);
  - no `__inputs`, no `id`, no hardcoded datasource UID other than the variables above.

## Hub secrets

All in namespace `observability`, created by `bin/hub-up.sh` when missing, never stored in the repo.

| Secret | Holds |
|---|---|
| `vmauth-tokens` | one key per spoke, `TOKEN_<NAME>` (uppercase, `-` becomes `_`) |
| `grafana-admin` | Grafana admin user and password |
| `grafana-oauth` | Keycloak client secret, only with the Keycloak overlay |
| `alertmanager-secrets` | webhook URLs and SMTP password, one file per key, mounted at `/etc/alertmanager/secrets/` |
| `loki-azure-credentials` | only with the Azure Blob overlay for Loki |
| `vmbackup-azure` | only with the backup CronJob |

## Alerts

- `alerts/metrics/*.yml`: Prometheus-format rule groups, evaluated by vmalert against `vm`.
- `alerts/logs/*.yml`: Prometheus-format rule groups with LogQL expressions, evaluated by the Loki ruler.
- `alerts/alertmanager.yml`: Alertmanager routing. Secrets (webhook URLs, SMTP password) are read from files under `/etc/alertmanager/secrets/`, never written in the repo.
- Every rule has labels `severity` (`critical`, `warning` or `info`) and, where it applies, keeps `cluster` in its output so notifications name the system.
- The always-firing rule is named `Watchdog`, `severity: none`.

## Versions (pinned, checked 2026-12-09)

| Component | Chart | Chart repo | Chart version | App version |
|---|---|---|---|---|
| VictoriaMetrics | `victoria-metrics-single` | `https://victoriametrics.github.io/helm-charts` | 0.53.0 | 1.158.0 |
| vmauth | `victoria-metrics-auth` | same | 0.48.0 | 1.158.0 |
| vmalert + Alertmanager | `victoria-metrics-alert` (bundles Alertmanager 0.35.0) | same | 0.55.0 | 1.158.0 |
| Loki | `loki` | `https://grafana-community.github.io/helm-charts` | 21.6.6 | 3.7.11 |
| Tempo | `tempo` | same | 3.2.1 | 3.1.1 |
| Grafana | `grafana` | same | 14.8.0 | 13.4.0 |
| Collector | `k8s-monitoring` | `https://grafana.github.io/helm-charts` | 4.6.3 | Alloy 1.22.0 |
