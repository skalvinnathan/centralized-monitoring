# Centralized Monitoring Dashboard

A comprehensive solution for monitoring multiple Kubernetes clusters from a single Grafana instance using Prometheus, Loki, and Grafana Alloy.

## Overview

This project provides an automated system to aggregate metrics and logs from multiple Kubernetes clusters into a centralized Grafana dashboard. Each remote cluster exposes its Prometheus and Loki endpoints, which are then configured as datasources in the central Grafana instance.

## Features

- **Multi-Cluster Monitoring** - Monitor unlimited Kubernetes clusters from a single dashboard
- **Automated Installation** - One-command installation of Prometheus, Loki, and Alloy
- **Auto-Configuration** - Automatic ingress creation and datasource provisioning
- **CI/CD Integration** - Azure DevOps pipeline for automated deployment
- **Flexible Authentication** - Support for basic auth, token auth, or no auth
- **Pre-built Dashboards** - Includes comprehensive Kubernetes monitoring dashboards
- **Log Aggregation** - Centralized logging with Loki
- **Distributed Tracing** - Optional Tempo integration

## Architecture

```
┌─────────────────────────────────────────────────────────────┐
│      Centralized Grafana (Central Monitoring Cluster)       │
│            https://<grafana-host>                  │
└─────────────────────────────────────────────────────────────┘
                            │
        ┌───────────────────┼───────────────────┐
        │                   │                   │
        ▼                   ▼                   ▼
┌──────────────┐    ┌──────────────┐    ┌──────────────┐
│ Remote       │    │ Remote       │    │ Remote       │
│ Cluster A    │    │ Cluster B    │    │ Cluster C    │
│              │    │              │    │              │
│ Prometheus ──┼────│ Prometheus ──┼────│ Prometheus ──┼──► Ingress
│ Loki ────────┼────│ Loki ────────┼────│ Loki ────────┼──► Endpoints
│ Alloy        │    │ Alloy        │    │ Alloy        │
└──────────────┘    └──────────────┘    └──────────────┘
```

## Prerequisites

- Kubernetes cluster with admin access
- `kubectl` configured with appropriate context
- Ingress controller installed (nginx recommended)
- DNS configured for your domain
- Helm 3.x installed
- Access to Azure DevOps (for pipeline automation)

## Quick Start

### 1. Install Monitoring Stack on Remote Cluster

If you don't have Prometheus/Loki on your cluster:

```bash
./install-monitoring-stack.sh \
  --namespace monitoring \
  --cluster-name my-cluster \
  --enable-prometheus \
  --enable-loki \
  --enable-k8s-monitoring \
  --yes
```

This automatically installs and creates ingress endpoints at:
- `https://prometheus-<cluster-name>.<domain>`
- `https://loki-<cluster-name>.<domain>`

### 2. Add Cluster to Configuration

Edit `config/clusters.yaml`:

```yaml
clusters:
  - name: my-cluster
    datasources:
      prometheus:
        auth:
          type: none
          username: ''
          password: ''
          token: ''
        tls:
          skip_verify: false
        url: https://prometheus-<cluster-name>.<domain>

      loki:
        auth:
          type: none
          username: ''
          password: ''
          token: ''
        tls:
          skip_verify: false
        url: https://loki-<cluster-name>.<domain>
```

### 3. Run Azure Pipeline

1. Navigate to Azure DevOps Pipelines
2. Select your pipeline
3. Click "Run pipeline"
4. Set `dry_run: false`
5. Click "Run"

### 4. Access Dashboard

Visit your centralized Grafana instance to view your multi-cluster dashboard.

## Installation Options

### Full Stack (Recommended)
```bash
./install-monitoring-stack.sh \
  --namespace monitoring \
  --cluster-name my-cluster \
  --enable-prometheus \
  --enable-loki \
  --enable-grafana \
  --enable-tempo \
  --enable-k8s-monitoring \
  --yes
```

### Minimal Setup (Prometheus + Loki Only)
```bash
./install-monitoring-stack.sh \
  --namespace monitoring \
  --cluster-name my-cluster \
  --disable-grafana \
  --disable-tempo \
  --enable-prometheus \
  --enable-loki \
  --yes
```

### Custom Storage
```bash
./install-monitoring-stack.sh \
  --namespace monitoring \
  --cluster-name my-cluster \
  --prometheus-storage 100Gi \
  --loki-storage 50Gi \
  --prometheus-retention 60d \
  --yes
```

### Uninstall
```bash
./install-monitoring-stack.sh \
  --namespace monitoring \
  --action uninstall \
  --yes
```

## Configuration

### Cluster Configuration

Clusters are configured in `config/clusters.yaml`. Each cluster requires:

- **name**: Unique cluster identifier
- **datasources**: Configuration for Prometheus, Loki, Tempo, Alertmanager
- **auth**: Authentication method (none, basic, token)
- **tls**: TLS verification settings
- **url**: Endpoint URL

### Authentication Examples

**No Authentication:**
```yaml
auth:
  type: none
  username: ''
  password: ''
  token: ''
```

**Basic Authentication:**
```yaml
auth:
  type: basic
  username: 'admin'
  password: 'password'
  token: ''
```

**Token Authentication:**
```yaml
auth:
  type: token
  username: ''
  password: ''
  token: 'bearer-token-here'
```

## Azure DevOps Pipeline

### Setup

1. **Create Variable Group** `grafana-secrets`:
   - `GRAFANA_URL`: Central Grafana URL
   - `GRAFANA_TOKEN`: Admin API token

2. **Create Pipeline:**
   - Point to `azure-pipelines.yml`
   - Link variable group

### Pipeline Parameters

- `dry_run`: Test without making changes (default: true)
- `central_folder`: Grafana folder name (default: 'Central')
- `config_path`: Path to config file (default: 'config/clusters.yaml')

## Project Structure

```
.
├── README.md                              # This file
├── CENTRALIZED-DASHBOARD-SETUP.md        # Detailed setup guide
├── QUICK-REFERENCE-CENTRALIZED-DASHBOARD.md  # Quick reference commands
├── install-monitoring-stack.sh            # Installation script
├── azure-pipelines.yml                    # Azure DevOps pipeline
├── grafana-provision.yml                  # Grafana provisioning config
├── config/
│   └── clusters.yaml                      # Cluster configuration
├── dashboards/                            # Pre-built Grafana dashboards
│   ├── 15196.json                        # Kubernetes cluster overview
│   ├── 15760.json                        # Node metrics
│   └── 6417.json                         # Pod metrics
└── scripts/
    ├── provision_grafana.py              # Python provisioning script
    ├── provision.sh                      # Shell provisioning script
    ├── provision-additive.sh             # Additive provisioning script
    └── lib/                              # Helper libraries
```

## Verification

### Check Installation
```bash
kubectl get pods -n monitoring
kubectl get svc -n monitoring
kubectl get ingress -n monitoring
```

### Test Endpoints
```bash
curl https://prometheus-<cluster-name>.<domain>/api/v1/status/config
curl https://loki-<cluster-name>.<domain>/ready
```

### Test Queries

In Grafana Explore:

**Prometheus:**
```promql
up{cluster="my-cluster"}
```

**Loki:**
```logql
{cluster="my-cluster"}
```

## Troubleshooting

### Datasource Connection Failed
- Verify ingress is accessible
- Check TLS configuration
- Verify DNS resolution
- Check network policies

### Authentication Failed
- Verify credentials in `clusters.yaml`
- Check token permissions
- Try `skip_verify: true` for testing

### No Metrics Showing
- Verify Prometheus is scraping metrics
- Check pod monitors/service monitors
- Verify time range in Grafana
- Check datasource selection

### Certificate Errors
For testing:
```yaml
tls:
  skip_verify: true
```

For production, install proper CA certificates or use cert-manager with Let's Encrypt.

## Documentation

- **[Detailed Setup Guide](CENTRALIZED-DASHBOARD-SETUP.md)** - Complete step-by-step instructions
- **[Quick Reference](QUICK-REFERENCE-CENTRALIZED-DASHBOARD.md)** - Common commands and quick fixes

## Important Links

- **Cluster Configuration:** `config/clusters.yaml`
- **Installation Script:** `install-monitoring-stack.sh`
- **Provisioning Scripts:** `scripts/`

## Manual Provisioning

To provision without pipeline:

```bash
export GRAFANA_URL="https://<grafana-url>"
export GRAFANA_TOKEN="your-api-token"

# Dry run
python scripts/provision_grafana.py \
  --config config/clusters.yaml \
  --dry-run \
  --central-folder Central

# Apply changes
python scripts/provision_grafana.py \
  --config config/clusters.yaml \
  --central-folder Central
```

## Components

- **Prometheus** - Metrics collection and storage
- **Loki** - Log aggregation and querying
- **Grafana** - Visualization and dashboarding (optional per cluster)
- **Tempo** - Distributed tracing (optional)
- **Alloy** - Telemetry collector (formerly Grafana Agent)

## Support

For issues or questions:
- Review the [Detailed Setup Guide](CENTRALIZED-DASHBOARD-SETUP.md)
- Check the [Quick Reference](QUICK-REFERENCE-CENTRALIZED-DASHBOARD.md)
- Consult official documentation:
  - [Grafana Docs](https://grafana.com/docs/)
  - [Prometheus Docs](https://prometheus.io/docs/)
  - [Loki Docs](https://grafana.com/docs/loki/)
  - [Grafana Alloy Docs](https://grafana.com/docs/alloy/)

## License

Copyright Symphony AI. All rights reserved.
