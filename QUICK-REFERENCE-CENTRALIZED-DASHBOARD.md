# Quick Reference: Adding Cluster to Centralized Dashboard

**Configuration File:** `config/clusters.yaml`

---

## Prerequisites Checklist
- [ ] Kubernetes cluster with admin access
- [ ] Ingress controller installed
- [ ] DNS configured for your domain

## Quick Start

### 1. Install Monitoring Stack on Remote Cluster (Only if you don't have Prometheus/Loki)

**Already have Prometheus and Loki on your remote cluster?** → Skip to [Step 4](#4-edit-clustersyaml)

**Need to install on your remote cluster?** → Run this command:

```bash
./install-monitoring-stack.sh \
  --namespace <your-namespace> \
  --cluster-name <cluster-name> \
  --enable-prometheus \
  --enable-loki \
  --enable-k8s-monitoring \
  --yes
```

> ✅ **Ingress is automatically created** by this script for Prometheus and Loki. Skip to step 4.
>
> 📍 **Install location:** Run this on the **remote cluster** you want to monitor, NOT the centralized monitoring cluster.
>
> If you have existing services, follow steps 2-3 to manually create ingress.

### 2. Create Ingress for Prometheus (Only if services already exist on remote cluster)

```bash
cat <<EOF | kubectl apply -f -
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: prometheus-ingress
  namespace: <your-namespace>
  annotations:
    kubernetes.io/ingress.class: nginx
spec:
  rules:
  - host: prometheus-<cluster-name>.<domain>
    http:
      paths:
      - path: /
        pathType: Prefix
        backend:
          service:
            name: <your-prometheus-service>
            port:
              number: 9090
EOF
```

### 3. Create Ingress for Loki (Only if services already exist on remote cluster)

```bash
cat <<EOF | kubectl apply -f -
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: loki-ingress
  namespace: <your-namespace>
  annotations:
    kubernetes.io/ingress.class: nginx
spec:
  rules:
  - host: loki-<cluster-name>.<domain>
    http:
      paths:
      - path: /
        pathType: Prefix
        backend:
          service:
            name: <your-loki-service>
            port:
              number: 80
EOF
```

### 4. Edit clusters.yaml

Add your remote cluster to `config/clusters.yaml` (edit in Azure DevOps):

```yaml
- name: <cluster-name>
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

### 5. Push to Azure DevOps

```bash
cd multidasbord
git add config/clusters.yaml
git commit -m "Add <cluster-name> to centralized monitoring"
git push origin main
```

### 6. Run Azure Pipeline

1. Go to Azure DevOps Pipelines
2. Select your pipeline
3. Click "Run pipeline"
4. Set `dry_run: false`
5. Click "Run"

## Verification Commands

Run these on your **remote cluster**:

```bash
# Check pods
kubectl get pods -n <your-namespace>

# Check ingress
kubectl get ingress -n <your-namespace>

# Test Prometheus
curl https://prometheus-<cluster-name>.<domain>/api/v1/status/config

# Test Loki
curl https://loki-<cluster-name>.<domain>/ready
```

## Azure DevOps Setup (First Time Only)

1. **Create Variable Group** `grafana-secrets`:
   - `GRAFANA_URL`: Your centralized Grafana URL
   - `GRAFANA_TOKEN`: <your-api-token>

2. **Create Pipeline:**
   - Point to `azure-pipelines.yml`
   - Link variable group

## Common Commands

All install commands should be run on your **remote cluster** (the cluster you want to monitor).

### Install Prometheus, Loki, and Alloy (recommended)
```bash
./install-monitoring-stack.sh \
  --namespace <your-namespace> \
  --cluster-name <cluster-name> \
  --enable-prometheus \
  --enable-loki \
  --enable-k8s-monitoring \
  --yes
```

### Install only Prometheus and Loki (minimal)
```bash
./install-monitoring-stack.sh \
  --namespace <your-namespace> \
  --cluster-name <cluster-name> \
  --disable-grafana \
  --disable-tempo \
  --disable-k8s-monitoring \
  --yes
```

### Uninstall monitoring stack
```bash
./install-monitoring-stack.sh \
  --namespace <your-namespace> \
  --action uninstall \
  --yes
```

### Manual provisioning (without pipeline)
```bash
export GRAFANA_URL="https://<grafana-url>"
export GRAFANA_TOKEN="your-token"

python scripts/provision_grafana.py \
  --config config/clusters.yaml \
  --central-folder Central
```

## Troubleshooting Quick Fixes

### Can't connect to datasource
```bash
# Test ingress
curl -v https://prometheus-<cluster-name>.<domain>/api/v1/status/config

# Check DNS
nslookup prometheus-<cluster-name>.<domain>

# For testing: disable TLS verification in clusters.yaml
tls:
  skip_verify: true
```

### Certificate errors
```yaml
# In clusters.yaml, set:
tls:
  skip_verify: true
```

### Authentication issues
```yaml
# For basic auth:
auth:
  type: basic
  username: 'user'
  password: 'pass'

# For token:
auth:
  type: token
  token: 'bearer-token'
```

## Important Files & Locations

**Configuration Files:**
- **Cluster Config:** `config/clusters.yaml`
- **Pipeline:** `azure-pipelines.yml`
- **Install Script:** `./install-monitoring-stack.sh` (run on remote cluster)
- **Full Guide:** `CENTRALIZED-DASHBOARD-SETUP.md`
