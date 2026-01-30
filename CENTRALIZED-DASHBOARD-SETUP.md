# Centralized Dashboard Setup Guide

This guide explains how to add clusters to the centralized Grafana dashboard for multi-cluster monitoring using Prometheus, Loki, and Alloy.

## Table of Contents
- [Overview](#overview)
- [Prerequisites](#prerequisites)
- [Step 1: Install Monitoring Stack](#step-1-install-monitoring-stack)
- [Step 2: Configure Ingress for Prometheus and Loki](#step-2-configure-ingress-for-prometheus-and-loki)
- [Step 3: Edit Cluster Configuration](#step-3-edit-cluster-configuration)
- [Step 4: Setup Azure DevOps Pipeline](#step-4-setup-azure-devops-pipeline)
- [Step 5: Verify Deployment](#step-5-verify-deployment)
- [Troubleshooting](#troubleshooting)

## Overview

The centralized dashboard system allows you to monitor multiple Kubernetes clusters from a single Grafana instance.

### How It Works

Each **remote cluster** (the cluster you want to monitor) runs its own monitoring services (Prometheus & Loki), which are exposed via ingress endpoints. These endpoints are then configured as datasources in the central Grafana, enabling unified monitoring across all your clusters.

**Important:** You install or configure the monitoring stack on the **remote cluster you want to monitor**, NOT on the centralized monitoring cluster.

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
 (Install here)      (Install here)      (Install here)
```

### Quick Summary

**If you DON'T have Prometheus/Loki:**
1. **Step 1:** Install monitoring stack using `install-monitoring-stack.sh` (installs Prometheus, Loki, Alloy + creates ingress automatically)
2. **Step 3:** Edit `clusters.yaml` in Azure DevOps to add your cluster
3. **Step 4:** Run Azure Pipeline to provision datasources and dashboards
4. **Step 5:** View your cluster in the centralized Grafana

**If you ALREADY have Prometheus/Loki:**
1. **Step 2:** Create ingress manually for your existing services
2. **Step 3:** Edit `clusters.yaml` in Azure DevOps to add your cluster
3. **Step 4:** Run Azure Pipeline to provision datasources and dashboards
4. **Step 5:** View your cluster in the centralized Grafana

---

## Prerequisites

Before adding a cluster to the centralized dashboard, ensure you have:

- Kubernetes cluster with admin access
- `kubectl` configured with appropriate context
- Ingress controller installed (nginx recommended)
- DNS configured for your domain
- Access to Azure DevOps for pipeline setup

## Step 1: Install Monitoring Stack on Remote Cluster

> **Do you already have Prometheus and Loki in your remote cluster (the cluster you want to monitor)?**
>
> ✅ **YES** - Skip this step! Go directly to [Step 2](#step-2-configure-ingress-for-prometheus-and-loki) to create ingress resources.
>
> ❌ **NO** - Continue below to install Prometheus, Loki, and Alloy using the script on your **remote cluster**.

---

### What Does install-monitoring-stack.sh Do?

The `install-monitoring-stack.sh` script automates the complete setup of your monitoring infrastructure. Use this only if you don't already have Prometheus and Loki installed.

✅ **Installs Core Components:**
- **Prometheus** - Metrics collection and storage
- **Loki** - Log aggregation and querying
- **Grafana** - Visualization and dashboarding (optional)
- **Tempo** - Distributed tracing (optional)
- **Alloy (k8s-monitoring)** - Advanced telemetry collector that automatically discovers and collects metrics, logs, and traces from your Kubernetes cluster

> 💡 **What is Alloy?**
> Alloy (formerly Grafana Agent) is the recommended collector for Kubernetes observability. It automatically:
> - Discovers pods, services, and nodes in your cluster
> - Scrapes metrics and sends them to Prometheus
> - Collects logs and forwards them to Loki
> - Captures traces and sends them to Tempo
> - Requires minimal configuration (works out-of-the-box)

✅ **Automatically Creates:**
- Kubernetes namespace
- Storage volumes (PVCs) for persistent data
- **Ingress resources** for external access to Prometheus, Loki, and Grafana
- Service monitors for automatic metric discovery
- RBAC permissions and service accounts

✅ **Configures:**
- Prometheus retention periods and storage
- Loki storage and compaction
- Grafana admin credentials
- Ingress hostnames based on cluster name

---

### Installation Command

**Recommended: Install with Alloy for Complete Observability**

Run this on your **remote cluster** (the cluster you want to monitor):

```bash
./install-monitoring-stack.sh \
  --namespace <your-namespace> \
  --cluster-name <your-cluster-name> \
  --domain-suffix <domain> \
  --enable-prometheus \
  --enable-loki \
  --enable-alloy \
  --yes
```

This will automatically:
- Deploy Prometheus, Loki, and Alloy on your remote cluster
- Create ingress endpoints like:
  - `https://prometheus-<cluster-name>.<domain>`
  - `https://loki-<cluster-name>.<domain>`

---

### Installation Options

**1. Install Prometheus, Loki, and Alloy (Recommended for Remote Clusters):**
```bash
./install-monitoring-stack.sh \
  --namespace <your-namespace> \
  --cluster-name <your-cluster-name> \
  --enable-prometheus \
  --enable-loki \
  --enable-k8s-monitoring \
  --yes
```
> **Note:**
> - Alloy (k8s-monitoring) collects metrics, logs, and traces and sends them to Prometheus/Loki
> - The flag `--enable-k8s-monitoring` installs Alloy. Some versions may also support `--enable-alloy`
> - Replace `<your-namespace>` with your desired namespace (e.g., `monitoring`, `observability`)

**2. Install Only Prometheus and Loki (Minimal Setup):**
```bash
./install-monitoring-stack.sh \
  --disable-grafana \
  --disable-tempo \
  --disable-k8s-monitoring \
  --namespace <your-namespace> \
  --cluster-name <your-cluster-name> \
  --yes
```

**3. Custom Storage Configuration:**
```bash
./install-monitoring-stack.sh \
  --prometheus-storage 100Gi \
  --loki-storage 50Gi \
  --prometheus-retention 60d \
  --namespace <your-namespace> \
  --cluster-name <your-cluster-name> \
  --yes
```

**4. Install Only Specific Components:**
```bash
# Only enable what you need
./install-monitoring-stack.sh \
  --disable-all \
  --enable-prometheus \
  --enable-loki \
  --namespace <your-namespace> \
  --yes
```

---

### Verify Installation

Check that all components are running on your remote cluster:

```bash
kubectl get pods -n <your-namespace>
kubectl get svc -n <your-namespace>
kubectl get ingress -n <your-namespace>
```

**Expected services:**
- Prometheus service (e.g., `monitoring-prometheus-kube-prometheus`)
- Loki gateway service (e.g., `monitoring-loki-gateway`)
- Grafana service (if enabled)
- Alloy service (if k8s-monitoring enabled)

**Expected ingress resources (automatically created by the script):**
- `prometheus-ingress` → `prometheus-<cluster-name>.<domain>`
- `loki-ingress` → `loki-<cluster-name>.<domain>`
- `grafana-ingress` → `grafana-<cluster-name>.<domain>` (if enabled)

## Step 2: Configure Ingress for Prometheus and Loki

> **⚠️ IMPORTANT:** If you used `install-monitoring-stack.sh` in Step 1, ingress resources are **already created automatically**. Skip to [Step 3](#step-3-edit-cluster-configuration).
>
> **Only follow this step if:**
> - You have existing Prometheus/Loki services on your remote cluster that were NOT installed by our script
> - You need to manually create ingress for pre-existing monitoring services

For the centralized dashboard to access your remote cluster metrics, you need to expose Prometheus and Loki via ingress endpoints.

### Create Ingress for Prometheus

Create file `prometheus-ingress.yaml` on your **remote cluster**:

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: prometheus-ingress
  namespace: <your-namespace>  # Replace with your actual namespace
  annotations:
    kubernetes.io/ingress.class: nginx
    cert-manager.io/cluster-issuer: letsencrypt-prod  # Optional: for HTTPS
    nginx.ingress.kubernetes.io/ssl-redirect: "true"
spec:
  rules:
  - host: prometheus-<cluster-name>.<domain>
    http:
      paths:
      - path: /
        pathType: Prefix
        backend:
          service:
            name: <your-prometheus-service-name>  # Replace with actual service name
            port:
              number: 9090
  tls:
  - hosts:
    - prometheus-<cluster-name>.<domain>
    secretName: prometheus-tls
```

### Create Ingress for Loki

Create file `loki-ingress.yaml` on your **remote cluster**:

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: loki-ingress
  namespace: <your-namespace>  # Replace with your actual namespace
  annotations:
    kubernetes.io/ingress.class: nginx
    cert-manager.io/cluster-issuer: letsencrypt-prod  # Optional: for HTTPS
    nginx.ingress.kubernetes.io/ssl-redirect: "true"
spec:
  rules:
  - host: loki-<cluster-name>.<domain>
    http:
      paths:
      - path: /
        pathType: Prefix
        backend:
          service:
            name: <your-loki-service-name>  # Replace with actual service name
            port:
              number: 80
  tls:
  - hosts:
    - loki-<cluster-name>.<domain>
    secretName: loki-tls
```

### Apply Ingress Configuration

Apply on your **remote cluster**:

```bash
kubectl apply -f prometheus-ingress.yaml
kubectl apply -f loki-ingress.yaml
```

### Verify Ingress

```bash
kubectl get ingress -n <your-namespace>
```

Test access (replace with your actual URLs):
```bash
curl https://prometheus-<cluster-name>.<domain>/api/v1/status/config
curl https://loki-<cluster-name>.<domain>/ready
```

## Step 3: Edit Cluster Configuration

The configuration file contains details for all monitored clusters. This configuration is stored in Azure DevOps and used by the pipeline to provision datasources and dashboards.

### Location

**Configuration file:** `config/clusters.yaml`

---

### Add Your Remote Cluster

Edit `config/clusters.yaml` and add your remote cluster configuration to the `clusters:` section:

```yaml
clusters:
# ... existing clusters ...

- name: <your-cluster-name>
  datasources:
    prometheus:
      auth:
        type: none  # or 'basic' or 'token' if auth is required
        username: ''
        password: ''
        token: ''
      tls:
        skip_verify: false  # set to true for self-signed certificates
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

    # Optional: Add Alertmanager if available
    alertmanager:
      auth:
        type: none
        username: ''
        password: ''
        token: ''
      tls:
        skip_verify: false
      url: https://alertmanager-<cluster-name>.<domain>

    # Optional: Add Tempo if available
    tempo:
      auth:
        type: none
        username: ''
        password: ''
        token: ''
      tls:
        skip_verify: false
      url: https://tempo-<cluster-name>.<domain>:3100
```

### Configuration with Authentication

If your services (Prometheus, Loki, Tempo, Alertmanager) require authentication, you can configure it for each datasource.

**Basic Authentication Example:**
```yaml
- name: <your-cluster-name>
  datasources:
    prometheus:
      auth:
        type: basic
        username: 'prometheus-user'
        password: 'your-password'
        token: ''
      tls:
        skip_verify: false
      url: https://prometheus-<cluster-name>.<domain>

    loki:
      auth:
        type: basic
        username: 'loki-user'
        password: 'your-password'
        token: ''
      tls:
        skip_verify: false
      url: https://loki-<cluster-name>.<domain>
```

**Token Authentication Example:**
```yaml
- name: <your-cluster-name>
  datasources:
    prometheus:
      auth:
        type: token
        username: ''
        password: ''
        token: 'your-bearer-token'
      tls:
        skip_verify: false
      url: https://prometheus-<cluster-name>.<domain>

    tempo:
      auth:
        type: token
        username: ''
        password: ''
        token: 'your-tempo-token'
      tls:
        skip_verify: false
      url: https://tempo-<cluster-name>.<domain>:3100
```

> **Note:** Authentication configuration works the same way for all datasources: Prometheus, Loki, Tempo, and Alertmanager. Choose the appropriate auth type (`none`, `basic`, or `token`) for each service.

## Step 4: Setup Azure DevOps Pipeline

The `multidasbord` folder is designed to be pushed to Azure DevOps and automated via pipeline.

### Repository Setup

1. **Push multidasbord folder to Azure DevOps:**
   ```bash
   cd multidasbord
   git init
   git add .
   git commit -m "Initial commit: centralized dashboard configuration"
   git remote add origin <your-azure-devops-repo-url>
   git push -u origin main
   ```

2. **Configure Variable Group:**

   In Azure DevOps, create a variable group named `grafana-secrets`:

   - Navigate to: Pipelines → Library → Variable groups
   - Click "+ Variable group"
   - Name: `grafana-secrets`
   - Add the following variables:
     - `GRAFANA_URL`: URL of your central Grafana instance
     - `GRAFANA_TOKEN`: API token with admin permissions (or use username/password)
     - `GRAFANA_USERNAME`: (optional) Grafana admin username
     - `GRAFANA_PASSWORD`: (optional) Grafana admin password

3. **Create Pipeline:**

   - Navigate to: Pipelines → Create Pipeline
   - Select: Azure Repos Git
   - Choose your repository
   - Select: Existing Azure Pipelines YAML file
   - Path: `/azure-pipelines.yml`
   - Click "Run"

### Pipeline Configuration

The pipeline file `azure-pipelines.yml` is pre-configured with:

- **Trigger:** Automatically runs on changes to `main` or `master` branch
- **Paths:** Monitors changes to `scripts/`, `config/clusters.yaml`
- **Parameters:**
  - `dry_run`: Test without making changes (default: true)
  - `central_folder`: Grafana folder name (default: 'Central')
  - `config_path`: Path to config file (default: 'config/clusters.yaml')

### Manual Pipeline Run

To run the pipeline manually:

1. Navigate to: Pipelines → Your pipeline
2. Click "Run pipeline"
3. Set parameters:
   - **dry_run:** `false` (to apply changes)
   - **central_folder:** `Central` (or your preferred folder name)
4. Click "Run"

### Pipeline Execution Steps

The pipeline will:
1. Checkout the repository
2. Install Python dependencies
3. Validate `config/clusters.yaml`
4. Run the provisioning script
5. Create/update datasources in Grafana
6. Create/update dashboards for each cluster
7. Create central overview dashboard
8. Upload state artifacts

## Step 5: Verify Deployment

### Check Pipeline Output

After pipeline execution, verify:

1. **Pipeline Success:**
   - Check Azure DevOps pipeline run status
   - Review logs for any errors

2. **State Artifact:**
   - Download `grafana-provision-state` artifact
   - Review `state.json` for created resources

3. **Grafana Verification:**

   Access the centralized Grafana instance.

   **In Grafana, verify:**

   a. **Check Data Sources:**
   - Navigate to: **Configuration → Data sources**
   - Verify datasources for your cluster exist:
     - `<cluster-name>-prometheus`
     - `<cluster-name>-loki`

   b. **Check Dashboards:**
   - Navigate to: **Dashboards → Browse**
   - Look for folder named **"Central"** (or your configured name)
   - Verify dashboards for each cluster
   - Open **"Multi-Cluster Overview"** dashboard to see all clusters

### Test Datasources

For each datasource in Grafana:
1. Go to Configuration → Data sources
2. Click on the datasource
3. Scroll down and click "Save & test"
4. Verify success message

### Test Queries

Run test queries in Grafana Explore:

**Prometheus:**
```promql
up{cluster="<cluster-name>"}
```

**Loki:**
```logql
{cluster="<cluster-name>"}
```

## Troubleshooting

### Common Issues

**1. Datasource Connection Failed**

Error: `Failed to connect to datasource`

Solutions:
- Verify ingress is accessible: `curl https://prometheus-<cluster-name>.<domain>/api/v1/status/config`
- Check TLS configuration in `clusters.yaml`
- Verify DNS resolution
- Check network policies/firewall rules

**2. Authentication Failed**

Error: `401 Unauthorized` or `403 Forbidden`

Solutions:
- Verify auth configuration in `clusters.yaml`
- Check if credentials are correct
- Ensure token has sufficient permissions
- Try `skip_verify: true` for testing

**3. Pipeline Fails with "Config file not found"**

Solutions:
- Verify `config/clusters.yaml` exists in repository
- Check `config_path` parameter in pipeline
- Ensure file is committed to git

**4. No Metrics Showing in Dashboard**

Solutions:
- Verify Prometheus is scraping metrics: Check `/targets` endpoint
- Ensure pod monitors/service monitors are configured
- Check time range in Grafana dashboard
- Verify correct datasource is selected

**5. Certificate Errors**

Error: `x509: certificate signed by unknown authority`

Solutions:
- For testing: Set `tls.skip_verify: true` in `clusters.yaml`
- For production: Install proper CA certificates
- Use cert-manager with Let's Encrypt

### Manual Provisioning

To provision manually without pipeline:

```bash
cd multidasbord

# Set environment variables
export GRAFANA_URL="https://<grafana-url>"
export GRAFANA_TOKEN="your-api-token"

# Dry run first
python scripts/provision_grafana.py \
  --config config/clusters.yaml \
  --dry-run \
  --central-folder Central

# Apply changes
python scripts/provision_grafana.py \
  --config config/clusters.yaml \
  --central-folder Central
```

### Logs and Debugging

Check monitoring stack logs on your remote cluster:
```bash
kubectl logs -n <your-namespace> -l app.kubernetes.io/name=prometheus
kubectl logs -n <your-namespace> -l app.kubernetes.io/name=loki
kubectl logs -n <your-namespace> -l app.kubernetes.io/name=grafana
```

Check ingress controller logs:
```bash
kubectl logs -n ingress-nginx -l app.kubernetes.io/name=ingress-nginx
```

## Next Steps

After successful setup:

1. **Customize Dashboards:** Modify dashboards in Grafana to suit your needs
2. **Setup Alerts:** Configure alerting rules in Prometheus/Grafana
3. **Add More Clusters:** Repeat steps 2-5 for additional clusters
4. **Backup Configuration:** Regularly backup `clusters.yaml` and Grafana dashboards
5. **Monitor Performance:** Keep an eye on central Grafana resource usage

## Reference

### Important Files

- **Cluster Configuration:** `config/clusters.yaml`
- **Installation Script:** `install-monitoring-stack.sh`
- **Provisioning Scripts:** `scripts/`

### Configuration Files

- **Configuration File:** `config/clusters.yaml`
- **Pipeline File:** `azure-pipelines.yml`
- **Provisioning Script:** `scripts/provision_grafana.py`
- **Installation Script:** `./install-monitoring-stack.sh`

### Documentation

For more help, refer to:
- Grafana documentation: https://grafana.com/docs/
- Prometheus documentation: https://prometheus.io/docs/
- Loki documentation: https://grafana.com/docs/loki/
- Grafana Alloy documentation: https://grafana.com/docs/alloy/
