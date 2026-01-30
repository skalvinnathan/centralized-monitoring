#!/bin/bash

# Monitoring Stack Installation Script
# Installs Prometheus, Grafana, Loki, Tempo, and k8s-monitoring (Alloy)

set -e

# Default values
NAMESPACE="centraized-monitoring"
CLUSTER_NAME=""  # Will be auto-detected or set by user
KUBE_CONTEXT=""  # Will use current context if not specified
DOMAIN_SUFFIX=""
GRAFANA_PASSWORD="admin"
PROMETHEUS_STORAGE="50Gi"
LOKI_STORAGE="30Gi"
TEMPO_STORAGE="20Gi"
GRAFANA_STORAGE="10Gi"
PROMETHEUS_RETENTION="30d"
INGRESS_CLASS="nginx"

# Component enable/disable flags
ENABLE_PROMETHEUS="true"
ENABLE_GRAFANA="true"
ENABLE_LOKI="true"
ENABLE_TEMPO="true"
ENABLE_K8S_MONITORING="true"

ACTION="install"
AUTO_CONFIRM="false"

# Color codes for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Help function
show_help() {
    cat << EOF
Usage: $0 [OPTIONS]

Monitoring Stack Installation Script
Automatically detects current Kubernetes context or allows manual configuration.

GENERAL OPTIONS:
    -n, --namespace NAMESPACE           Kubernetes namespace (default: kalvinm)
    -c, --cluster-name NAME             Cluster name (auto-detected from context if not set)
    -k, --context CONTEXT               Kubernetes context (uses current context if not set)
    -d, --domain-suffix SUFFIX          Domain suffix for ingress hosts
    -a, --action ACTION                 Action: install|uninstall|verify|upgrade (default: install)
    -y, --yes                           Skip confirmation prompts
    -h, --help                          Show this help message

COMPONENT SELECTION:
    --enable-prometheus                 Enable Prometheus installation (default: true)
    --disable-prometheus                Disable Prometheus installation
    --enable-grafana                    Enable Grafana installation (default: true)
    --disable-grafana                   Disable Grafana installation
    --enable-loki                       Enable Loki installation (default: true)
    --disable-loki                      Disable Loki installation
    --enable-tempo                      Enable Tempo installation (default: true)
    --disable-tempo                     Disable Tempo installation
    --enable-k8s-monitoring             Enable k8s-monitoring/Alloy (default: true)
    --disable-k8s-monitoring            Disable k8s-monitoring/Alloy

    --disable-all                       Disable all components (use with --enable-* to select specific ones)

CONFIGURATION OPTIONS:
    -p, --grafana-password PASSWORD     Grafana admin password (default: admin)
    --prometheus-storage SIZE           Prometheus storage size (default: 50Gi)
    --loki-storage SIZE                 Loki storage size (default: 30Gi)
    --tempo-storage SIZE                Tempo storage size (default: 20Gi)
    --grafana-storage SIZE              Grafana storage size (default: 10Gi)
    --prometheus-retention PERIOD       Prometheus retention period (default: 30d)
    --ingress-class CLASS               Ingress class name (default: nginx)

EXAMPLES:
    # Install everything with auto-detected cluster
    $0

    # Install only Prometheus and Grafana
    $0 --disable-all --enable-prometheus --enable-grafana

    # Install only Loki and Tempo
    $0 --disable-prometheus --disable-grafana --disable-k8s-monitoring

    # Install without Grafana
    $0 --disable-grafana

    # Install in custom namespace with specific cluster
    $0 --namespace monitoring --cluster-name prod-01

    # Uninstall everything
    $0 --action uninstall --namespace kalvinm

    # Verify installation
    $0 --action verify

EOF
}

# Parse command line arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        -n|--namespace)
            NAMESPACE="$2"
            shift 2
            ;;
        -c|--cluster-name)
            CLUSTER_NAME="$2"
            shift 2
            ;;
        -k|--context)
            KUBE_CONTEXT="$2"
            shift 2
            ;;
        -d|--domain-suffix)
            DOMAIN_SUFFIX="$2"
            shift 2
            ;;
        -p|--grafana-password)
            GRAFANA_PASSWORD="$2"
            shift 2
            ;;
        --prometheus-storage)
            PROMETHEUS_STORAGE="$2"
            shift 2
            ;;
        --loki-storage)
            LOKI_STORAGE="$2"
            shift 2
            ;;
        --tempo-storage)
            TEMPO_STORAGE="$2"
            shift 2
            ;;
        --grafana-storage)
            GRAFANA_STORAGE="$2"
            shift 2
            ;;
        --prometheus-retention)
            PROMETHEUS_RETENTION="$2"
            shift 2
            ;;
        --ingress-class)
            INGRESS_CLASS="$2"
            shift 2
            ;;
        --enable-prometheus)
            ENABLE_PROMETHEUS="true"
            shift
            ;;
        --disable-prometheus)
            ENABLE_PROMETHEUS="false"
            shift
            ;;
        --enable-grafana)
            ENABLE_GRAFANA="true"
            shift
            ;;
        --disable-grafana)
            ENABLE_GRAFANA="false"
            shift
            ;;
        --enable-loki)
            ENABLE_LOKI="true"
            shift
            ;;
        --disable-loki)
            ENABLE_LOKI="false"
            shift
            ;;
        --enable-tempo)
            ENABLE_TEMPO="true"
            shift
            ;;
        --disable-tempo)
            ENABLE_TEMPO="false"
            shift
            ;;
        --enable-k8s-monitoring)
            ENABLE_K8S_MONITORING="true"
            shift
            ;;
        --disable-k8s-monitoring)
            ENABLE_K8S_MONITORING="false"
            shift
            ;;
        --disable-all)
            ENABLE_PROMETHEUS="false"
            ENABLE_GRAFANA="false"
            ENABLE_LOKI="false"
            ENABLE_TEMPO="false"
            ENABLE_K8S_MONITORING="false"
            shift
            ;;
        -a|--action)
            ACTION="$2"
            shift 2
            ;;
        -y|--yes)
            AUTO_CONFIRM="true"
            shift
            ;;
        -h|--help)
            show_help
            exit 0
            ;;
        *)
            echo -e "${RED}Unknown option: $1${NC}"
            show_help
            exit 1
            ;;
    esac
done

# Get kubectl command with context
get_kubectl_cmd() {
    if [[ -n "$KUBE_CONTEXT" ]]; then
        echo "kubectl --context=${KUBE_CONTEXT}"
    else
        echo "kubectl"
    fi
}

# Get helm command with kube-context
get_helm_cmd() {
    if [[ -n "$KUBE_CONTEXT" ]]; then
        echo "helm --kube-context=${KUBE_CONTEXT}"
    else
        echo "helm"
    fi
}

# Detect current Kubernetes context
detect_k8s_context() {
    local current_context
    local kubectl_cmd=$(get_kubectl_cmd)
    current_context=$($kubectl_cmd config current-context 2>/dev/null || echo "")

    if [[ -z "$current_context" ]]; then
        echo -e "${RED}Error: No Kubernetes context found${NC}"
        echo "Please configure kubectl and set a context first"
        exit 1
    fi

    echo "$current_context"
}

# Extract cluster info from context
get_cluster_info() {
    local context="$1"
    local cluster_name
    local kubectl_cmd=$(get_kubectl_cmd)

    # Try to get cluster name from context
    cluster_name=$($kubectl_cmd config view -o jsonpath="{.contexts[?(@.name=='$context')].context.cluster}" 2>/dev/null || echo "")

    # If cluster name contains common patterns, extract meaningful name
    if [[ "$cluster_name" =~ -([0-9]+) ]]; then
        echo "${BASH_REMATCH[1]}"
    elif [[ "$cluster_name" =~ _([^_]+)$ ]]; then
        echo "${BASH_REMATCH[1]}"
    else
        echo "${cluster_name##*-}"
    fi
}

# Show current context and get confirmation
confirm_context() {
    local current_context=$(detect_k8s_context)
    local cluster_info=$(get_cluster_info "$current_context")

    # Auto-detect cluster name if not provided
    if [[ -z "$CLUSTER_NAME" ]]; then
        CLUSTER_NAME="$cluster_info"
    fi

    local kubectl_cmd=$(get_kubectl_cmd)

    echo -e "${BLUE}=== Current Kubernetes Context ===${NC}"
    echo "Context:        $current_context"
    echo "Cluster Name:   $CLUSTER_NAME"
    echo ""

    $kubectl_cmd cluster-info 2>/dev/null | head -n 1 || echo "Cluster info not available"
    echo ""

    if [[ "$AUTO_CONFIRM" != "true" ]]; then
        read -p "Is this the correct cluster? (y/n) " -n 1 -r
        echo
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
            echo -e "${YELLOW}Please switch to the correct context using:${NC}"
            echo "  kubectl config use-context <context-name>"
            echo ""
            echo "Or specify cluster name manually:"
            echo "  $0 --cluster-name <name>"
            exit 1
        fi

        # Allow user to override cluster name
        echo ""
        read -p "Use cluster name '$CLUSTER_NAME' for URLs? (y/n) " -n 1 -r
        echo
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
            read -p "Enter cluster name: " CLUSTER_NAME
        fi
    fi
}

# Construct URLs
setup_urls() {
    PROMETHEUS_URL="prometheus-${CLUSTER_NAME}.${DOMAIN_SUFFIX}"
    GRAFANA_URL="grafana-${CLUSTER_NAME}.${DOMAIN_SUFFIX}"
    LOKI_URL="loki-${CLUSTER_NAME}.${DOMAIN_SUFFIX}"
    TEMPO_URL="tempo-${CLUSTER_NAME}.${DOMAIN_SUFFIX}"

    # Service URLs (internal)
    PROMETHEUS_SERVICE_URL="http://monitoring-prometheus-kube-prometheus-stack-prometheus.${NAMESPACE}.svc.cluster.local:9090/api/v1/write"
    LOKI_SERVICE_URL="http://monitoring-loki-gateway.${NAMESPACE}.svc.cluster.local:80/loki/api/v1/push"
    LOKI_DATASOURCE_URL="http://monitoring-loki-gateway.${NAMESPACE}.svc.cluster.local:80"
    TEMPO_SERVICE_URL="http://monitoring-tempo.${NAMESPACE}.svc.cluster.local:4317"
    TEMPO_DATASOURCE_URL="http://monitoring-tempo.${NAMESPACE}.svc.cluster.local:3100"
}

# Print configuration
print_config() {
    echo -e "${GREEN}=== Installation Configuration ===${NC}"
    echo "Namespace:              ${NAMESPACE}"
    echo "Cluster Name:           ${CLUSTER_NAME}"
    echo "Domain Suffix:          ${DOMAIN_SUFFIX}"
    echo ""
    echo -e "${GREEN}=== Components ===${NC}"
    echo "Prometheus:             $([ "$ENABLE_PROMETHEUS" == "true" ] && echo "✓ Enabled" || echo "✗ Disabled")"
    echo "Grafana:                $([ "$ENABLE_GRAFANA" == "true" ] && echo "✓ Enabled" || echo "✗ Disabled")"
    echo "Loki:                   $([ "$ENABLE_LOKI" == "true" ] && echo "✓ Enabled" || echo "✗ Disabled")"
    echo "Tempo:                  $([ "$ENABLE_TEMPO" == "true" ] && echo "✓ Enabled" || echo "✗ Disabled")"
    echo "k8s-monitoring (Alloy): $([ "$ENABLE_K8S_MONITORING" == "true" ] && echo "✓ Enabled" || echo "✗ Disabled")"
    echo ""
    echo -e "${GREEN}=== Storage Configuration ===${NC}"
    [ "$ENABLE_PROMETHEUS" == "true" ] && echo "Prometheus Storage:     ${PROMETHEUS_STORAGE}"
    [ "$ENABLE_PROMETHEUS" == "true" ] && echo "Prometheus Retention:   ${PROMETHEUS_RETENTION}"
    [ "$ENABLE_GRAFANA" == "true" ] && echo "Grafana Storage:        ${GRAFANA_STORAGE}"
    [ "$ENABLE_LOKI" == "true" ] && echo "Loki Storage:           ${LOKI_STORAGE}"
    [ "$ENABLE_TEMPO" == "true" ] && echo "Tempo Storage:          ${TEMPO_STORAGE}"
    echo "Ingress Class:          ${INGRESS_CLASS}"
    echo ""
    echo -e "${GREEN}=== Access URLs ===${NC}"
    [ "$ENABLE_PROMETHEUS" == "true" ] && echo "Prometheus:             http://${PROMETHEUS_URL}"
    [ "$ENABLE_GRAFANA" == "true" ] && echo "Grafana:                http://${GRAFANA_URL} (admin/${GRAFANA_PASSWORD})"
    [ "$ENABLE_LOKI" == "true" ] && echo "Loki:                   http://${LOKI_URL}"
    [ "$ENABLE_TEMPO" == "true" ] && echo "Tempo:                  http://${TEMPO_URL}"
    echo ""
}

# Setup prerequisites
setup_prerequisites() {
    local kubectl_cmd=$(get_kubectl_cmd)
    local helm_cmd=$(get_helm_cmd)

    echo -e "${GREEN}=== Setting up prerequisites ===${NC}"

    echo "Adding Helm repositories..."
    $helm_cmd repo add prometheus-community https://prometheus-community.github.io/helm-charts 2>/dev/null || true
    $helm_cmd repo add grafana https://grafana.github.io/helm-charts 2>/dev/null || true
    $helm_cmd repo update

    echo "Namespace ${NAMESPACE} will be created automatically by Helm if it doesn't exist"

    echo -e "${GREEN}Prerequisites setup complete${NC}\n"
}

# Install Prometheus Stack
install_prometheus() {
    if [[ "$ENABLE_PROMETHEUS" != "true" ]]; then
        echo -e "${YELLOW}Skipping Prometheus installation${NC}"
        return
    fi

    echo -e "${GREEN}=== Installing Prometheus Stack ===${NC}"

    local helm_cmd=$(get_helm_cmd)

    PROMETHEUS_ARGS=(
        "upgrade"
        "--install"
        "monitoring-prometheus"
        "prometheus-community/kube-prometheus-stack"
        "--namespace" "${NAMESPACE}"
        "--create-namespace"
        "--version" "65.7.0"
        "--set" "prometheus.prometheusSpec.enableRemoteWriteReceiver=true"
        "--set" "prometheus.prometheusSpec.retention=${PROMETHEUS_RETENTION}"
        "--set" "prometheus.prometheusSpec.storageSpec.volumeClaimTemplate.spec.accessModes[0]=ReadWriteOnce"
        "--set" "prometheus.prometheusSpec.storageSpec.volumeClaimTemplate.spec.resources.requests.storage=${PROMETHEUS_STORAGE}"
        "--set" "prometheus.ingress.enabled=true"
        "--set" "prometheus.ingress.ingressClassName=${INGRESS_CLASS}"
        "--set" "prometheus.ingress.hosts[0]=${PROMETHEUS_URL}"
        "--set" "prometheus.ingress.paths[0]=/"
        "--set-string" "prometheus.ingress.annotations.nginx\\.ingress\\.kubernetes\\.io/ssl-redirect=false"
        "--set-string" "kube-state-metrics.podAnnotations.kubernetes\\.azure\\.com/set-kube-service-host-fqdn=true"
    )

    if [[ "$ENABLE_GRAFANA" == "true" ]]; then
        PROMETHEUS_ARGS+=(
            "--set" "grafana.enabled=true"
            "--set" "grafana.adminPassword=${GRAFANA_PASSWORD}"
            "--set" "grafana.persistence.enabled=true"
            "--set" "grafana.persistence.size=${GRAFANA_STORAGE}"
            "--set" "grafana.persistence.storageClassName=default"
        )

        # Add Loki datasource if enabled
        if [[ "$ENABLE_LOKI" == "true" ]]; then
            PROMETHEUS_ARGS+=(
                "--set" "grafana.additionalDataSources[0].name=Loki"
                "--set" "grafana.additionalDataSources[0].type=loki"
                "--set" "grafana.additionalDataSources[0].url=${LOKI_DATASOURCE_URL}"
                "--set" "grafana.additionalDataSources[0].access=proxy"
            )
        fi

        # Add Tempo datasource if enabled
        if [[ "$ENABLE_TEMPO" == "true" ]]; then
            local tempo_index=0
            [[ "$ENABLE_LOKI" == "true" ]] && tempo_index=1
            PROMETHEUS_ARGS+=(
                "--set" "grafana.additionalDataSources[${tempo_index}].name=Tempo"
                "--set" "grafana.additionalDataSources[${tempo_index}].type=tempo"
                "--set" "grafana.additionalDataSources[${tempo_index}].url=${TEMPO_DATASOURCE_URL}"
                "--set" "grafana.additionalDataSources[${tempo_index}].access=proxy"
            )
        fi

        PROMETHEUS_ARGS+=(
            "--set" "grafana.ingress.enabled=true"
            "--set" "grafana.ingress.ingressClassName=${INGRESS_CLASS}"
            "--set-string" "grafana.ingress.hosts[0]=${GRAFANA_URL}"
            "--set-string" "grafana.ingress.annotations.nginx\\.ingress\\.kubernetes\\.io/ssl-redirect=false"
        )
    else
        PROMETHEUS_ARGS+=(
            "--set" "grafana.enabled=false"
        )
    fi

    $helm_cmd "${PROMETHEUS_ARGS[@]}"
    echo -e "${GREEN}Prometheus Stack installed/upgraded${NC}\n"
}

# Install Loki
install_loki() {
    if [[ "$ENABLE_LOKI" != "true" ]]; then
        echo -e "${YELLOW}Skipping Loki installation${NC}"
        return
    fi

    echo -e "${GREEN}=== Installing Loki ===${NC}"

    local helm_cmd=$(get_helm_cmd)

    $helm_cmd upgrade --install monitoring-loki grafana/loki \
        --namespace "${NAMESPACE}" \
        --create-namespace \
        --version 6.21.0 \
        --set deploymentMode=SingleBinary \
        --set loki.auth_enabled=false \
        --set loki.commonConfig.replication_factor=1 \
        --set loki.storage.type=filesystem \
        --set singleBinary.replicas=1 \
        --set singleBinary.persistence.enabled=true \
        --set singleBinary.persistence.size="${LOKI_STORAGE}" \
        --set gateway.enabled=true \
        --set read.replicas=0 \
        --set write.replicas=0 \
        --set backend.replicas=0 \
        --set loki.schemaConfig.configs[0].from=2024-01-01 \
        --set loki.schemaConfig.configs[0].store=tsdb \
        --set loki.schemaConfig.configs[0].object_store=filesystem \
        --set loki.schemaConfig.configs[0].schema=v13 \
        --set loki.schemaConfig.configs[0].index.prefix=loki_index_ \
        --set loki.schemaConfig.configs[0].index.period=24h \
        --set gateway.ingress.enabled=true \
        --set gateway.ingress.ingressClassName="${INGRESS_CLASS}" \
        --set "gateway.ingress.hosts[0].host=${LOKI_URL}" \
        --set "gateway.ingress.hosts[0].paths[0].path=/" \
        --set "gateway.ingress.hosts[0].paths[0].pathType=Prefix" \
        --set-string "gateway.ingress.annotations.nginx\\.ingress\\.kubernetes\\.io/ssl-redirect=false" \
        --set-string "gateway.ingress.annotations.nginx\\.ingress\\.kubernetes\\.io/proxy-body-size=50m"

    echo -e "${GREEN}Loki installed/upgraded${NC}\n"
}

# Install Tempo
install_tempo() {
    if [[ "$ENABLE_TEMPO" != "true" ]]; then
        echo -e "${YELLOW}Skipping Tempo installation${NC}"
        return
    fi

    echo -e "${GREEN}=== Installing Tempo ===${NC}"

    local helm_cmd=$(get_helm_cmd)

    $helm_cmd upgrade --install monitoring-tempo grafana/tempo \
        --namespace "${NAMESPACE}" \
        --create-namespace \
        --version 1.10.1 \
        --set deploymentMode=SingleBinary \
        --set singleBinary.replicas=1 \
        --set singleBinary.persistence.enabled=true \
        --set singleBinary.persistence.size="${TEMPO_STORAGE}" \
        --set ingress.enabled=true \
        --set ingress.ingressClassName="${INGRESS_CLASS}" \
        --set "ingress.hosts[0].host=${TEMPO_URL}" \
        --set "ingress.hosts[0].paths[0].path=/" \
        --set "ingress.hosts[0].paths[0].pathType=Prefix" \
        --set-string "ingress.annotations.nginx\\.ingress\\.kubernetes\\.io/ssl-redirect=false"

    echo -e "${GREEN}Tempo installed/upgraded${NC}\n"
}

# Install k8s-monitoring
install_k8s_monitoring() {
    if [[ "$ENABLE_K8S_MONITORING" != "true" ]]; then
        echo -e "${YELLOW}Skipping k8s-monitoring installation${NC}"
        return
    fi

    # Check if required backends are enabled
    if [[ "$ENABLE_PROMETHEUS" != "true" && "$ENABLE_LOKI" != "true" && "$ENABLE_TEMPO" != "true" ]]; then
        echo -e "${RED}Error: k8s-monitoring requires at least one backend (Prometheus, Loki, or Tempo) to be enabled${NC}"
        return
    fi

    echo -e "${GREEN}=== Installing k8s-monitoring (Alloy Collectors) ===${NC}"

    local helm_cmd=$(get_helm_cmd)

    K8S_MON_ARGS=(
        "upgrade"
        "--install"
        "k8s-monitoring"
        "grafana/k8s-monitoring"
        "--namespace" "${NAMESPACE}"
        "--create-namespace"
        "--version" "3.7.1"
        "--set" "cluster.name=${CLUSTER_NAME}"
        "--set" "global.scrapeInterval=60s"
        "--set" "global.scrapeTimeout=10s"
        "--set" "global.maxCacheSize=100000"
    )

    # Add destinations based on enabled components
    local dest_index=0

    if [[ "$ENABLE_PROMETHEUS" == "true" ]]; then
        K8S_MON_ARGS+=(
            "--set" "destinations[${dest_index}].name=prometheus"
            "--set" "destinations[${dest_index}].type=prometheus"
            "--set" "destinations[${dest_index}].url=${PROMETHEUS_SERVICE_URL}"
        )
        ((dest_index++))
    fi

    if [[ "$ENABLE_LOKI" == "true" ]]; then
        K8S_MON_ARGS+=(
            "--set" "destinations[${dest_index}].name=loki"
            "--set" "destinations[${dest_index}].type=loki"
            "--set" "destinations[${dest_index}].url=${LOKI_SERVICE_URL}"
        )
        ((dest_index++))
    fi

    if [[ "$ENABLE_TEMPO" == "true" ]]; then
        K8S_MON_ARGS+=(
            "--set" "destinations[${dest_index}].name=tempo"
            "--set" "destinations[${dest_index}].type=otlp"
            "--set" "destinations[${dest_index}].url=${TEMPO_SERVICE_URL}"
            "--set" "destinations[${dest_index}].protocol=grpc"
        )
    fi

    # Metrics features - require Prometheus
    if [[ "$ENABLE_PROMETHEUS" == "true" ]]; then
        K8S_MON_ARGS+=(
            "--set" "clusterMetrics.enabled=true"
            "--set-string" "clusterMetrics.kube-state-metrics.podAnnotations.kubernetes\\.azure\\.com/set-kube-service-host-fqdn=true"
            "--set" "prometheusOperatorObjects.enabled=true"
            "--set" "alloy-metrics.enabled=true"
            "--set-string" "alloy-metrics.controller.podAnnotations.kubernetes\\.azure\\.com/set-kube-service-host-fqdn=true"
        )
    else
        K8S_MON_ARGS+=(
            "--set" "clusterMetrics.enabled=false"
            "--set" "prometheusOperatorObjects.enabled=false"
            "--set" "alloy-metrics.enabled=false"
        )
    fi

    # Logs features - require Loki
    if [[ "$ENABLE_LOKI" == "true" ]]; then
        K8S_MON_ARGS+=(
            "--set" "clusterEvents.enabled=true"
            "--set" "nodeLogs.enabled=true"
            "--set" "podLogs.enabled=true"
            "--set" "podLogsViaKubernetesApi.enabled=true"
            "--set" "alloy-logs.enabled=true"
            "--set-string" "alloy-logs.controller.podAnnotations.kubernetes\\.azure\\.com/set-kube-service-host-fqdn=true"
            "--set" "alloy-logs.alloy.clustering.enabled=true"
        )
    else
        K8S_MON_ARGS+=(
            "--set" "clusterEvents.enabled=false"
            "--set" "nodeLogs.enabled=false"
            "--set" "podLogs.enabled=false"
            "--set" "podLogsViaKubernetesApi.enabled=false"
            "--set" "alloy-logs.enabled=false"
        )
    fi

    # Application Observability and traces - require Tempo
    if [[ "$ENABLE_TEMPO" == "true" ]]; then
        K8S_MON_ARGS+=(
            "--set" "applicationObservability.enabled=true"
            "--set" "applicationObservability.receivers.otlp.grpc.enabled=true"
            "--set" "applicationObservability.receivers.otlp.http.enabled=true"
            "--set" "autoInstrumentation.enabled=true"
            "--set" "annotationAutodiscovery.enabled=true"
            "--set" "alloy-receiver.enabled=true"
            "--set-string" "alloy-receiver.controller.podAnnotations.kubernetes\\.azure\\.com/set-kube-service-host-fqdn=true"
            "--set" "alloy-receiver.extraService.enabled=true"
            "--set" "alloy-receiver.extraService.name=alloy"
        )
    else
        K8S_MON_ARGS+=(
            "--set" "applicationObservability.enabled=false"
            "--set" "autoInstrumentation.enabled=false"
            "--set" "annotationAutodiscovery.enabled=false"
            "--set" "alloy-receiver.enabled=false"
        )
    fi

    # Common settings
    K8S_MON_ARGS+=(
        "--set" "profiling.enabled=false"
        "--set" "profilesReceiver.enabled=false"
        "--set" "selfReporting.enabled=true"
        "--set" "alloy-singleton.enabled=true"
        "--set-string" "alloy-singleton.controller.podAnnotations.kubernetes\\.azure\\.com/set-kube-service-host-fqdn=true"
        "--set" "alloy-profiles.enabled=false"
        "--set" "alloy-operator.deploy=true"
        "--set" "alloy-operator.waitForAlloyRemoval.enabled=true"
    )

    $helm_cmd "${K8S_MON_ARGS[@]}"
    echo -e "${GREEN}k8s-monitoring installed/upgraded${NC}\n"
}

# Install all components
install_all() {
    # Check if at least one component is enabled
    if [[ "$ENABLE_PROMETHEUS" != "true" && "$ENABLE_LOKI" != "true" && "$ENABLE_TEMPO" != "true" && "$ENABLE_K8S_MONITORING" != "true" ]]; then
        echo -e "${RED}Error: At least one component must be enabled${NC}"
        exit 1
    fi

    confirm_context
    setup_urls
    print_config

    if [[ "$AUTO_CONFIRM" != "true" ]]; then
        echo -e "${YELLOW}This will install the monitoring stack with the above configuration.${NC}"
        read -p "Continue? (y/n) " -n 1 -r
        echo
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
            echo "Installation cancelled"
            exit 0
        fi
    fi

    setup_prerequisites

    # Install components in order
    install_prometheus
    install_loki
    install_tempo
    install_k8s_monitoring

    echo -e "${GREEN}=== Installation Complete ===${NC}"
    echo ""
    echo "Access URLs (configure DNS to point to your ingress):"
    [ "$ENABLE_PROMETHEUS" == "true" ] && echo "  Prometheus: http://${PROMETHEUS_URL}"
    [ "$ENABLE_GRAFANA" == "true" ] && echo "  Grafana:    http://${GRAFANA_URL} (admin/${GRAFANA_PASSWORD})"
    [ "$ENABLE_LOKI" == "true" ] && echo "  Loki:       http://${LOKI_URL}"
    [ "$ENABLE_TEMPO" == "true" ] && echo "  Tempo:      http://${TEMPO_URL}"
    echo ""
    echo "Run verification with:"
    echo "  $0 --action verify --namespace ${NAMESPACE}"
}

# Uninstall all components
uninstall_all() {
    confirm_context

    local helm_cmd=$(get_helm_cmd)
    local kubectl_cmd=$(get_kubectl_cmd)

    echo -e "${YELLOW}=== Uninstalling Monitoring Stack ===${NC}"
    echo "Namespace: ${NAMESPACE}"
    echo ""

    if [[ "$AUTO_CONFIRM" != "true" ]]; then
        read -p "Are you sure you want to uninstall everything in namespace ${NAMESPACE}? (y/n) " -n 1 -r
        echo
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
            echo "Uninstall cancelled"
            exit 0
        fi
    fi

    echo "Uninstalling k8s-monitoring..."
    $helm_cmd uninstall k8s-monitoring -n "${NAMESPACE}" 2>/dev/null || echo "k8s-monitoring not found"

    echo "Uninstalling Tempo..."
    $helm_cmd uninstall monitoring-tempo -n "${NAMESPACE}" 2>/dev/null || echo "monitoring-tempo not found"

    echo "Uninstalling Loki..."
    $helm_cmd uninstall monitoring-loki -n "${NAMESPACE}" 2>/dev/null || echo "monitoring-loki not found"

    echo "Uninstalling Prometheus..."
    $helm_cmd uninstall monitoring-prometheus -n "${NAMESPACE}" 2>/dev/null || echo "monitoring-prometheus not found"

    echo ""
    if [[ "$AUTO_CONFIRM" != "true" ]]; then
        read -p "Delete namespace ${NAMESPACE}? (y/n) " -n 1 -r
        echo
        if [[ $REPLY =~ ^[Yy]$ ]]; then
            echo "Deleting namespace..."
            $kubectl_cmd delete namespace "${NAMESPACE}" 2>/dev/null || echo "Namespace not found"
        fi
    else
        echo "Skipping namespace deletion (use manual deletion if needed)"
    fi

    echo -e "${GREEN}Uninstall complete${NC}"
}

# Verify installation
verify_installation() {
    local helm_cmd=$(get_helm_cmd)
    local kubectl_cmd=$(get_kubectl_cmd)

    echo -e "${GREEN}=== Verifying Installation ===${NC}"
    echo "Namespace: ${NAMESPACE}"
    echo ""

    echo "Helm Releases:"
    $helm_cmd list -n "${NAMESPACE}"
    echo ""

    echo "Pods:"
    $kubectl_cmd get pods -n "${NAMESPACE}" -o wide
    echo ""

    echo "Services:"
    $kubectl_cmd get svc -n "${NAMESPACE}"
    echo ""

    echo "Ingress:"
    $kubectl_cmd get ingress -n "${NAMESPACE}"
    echo ""

    echo "PVCs:"
    $kubectl_cmd get pvc -n "${NAMESPACE}"
    echo ""

    echo -e "${BLUE}Checking pod health...${NC}"
    NOT_RUNNING=$($kubectl_cmd get pods -n "${NAMESPACE}" --no-headers 2>/dev/null | grep -v "Running\|Completed" | wc -l)
    if [[ $NOT_RUNNING -eq 0 ]]; then
        echo -e "${GREEN}✓ All pods are running${NC}"
    else
        echo -e "${YELLOW}⚠ $NOT_RUNNING pod(s) not in Running state${NC}"
        $kubectl_cmd get pods -n "${NAMESPACE}" | grep -v "Running\|Completed" || true
    fi
}

# Upgrade components
upgrade_stack() {
    confirm_context

    local helm_cmd=$(get_helm_cmd)

    echo -e "${GREEN}=== Upgrading Monitoring Stack ===${NC}"
    echo "This will upgrade installed components with current values"
    echo ""

    if [[ "$AUTO_CONFIRM" != "true" ]]; then
        read -p "Continue? (y/n) " -n 1 -r
        echo
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
            echo "Upgrade cancelled"
            exit 0
        fi
    fi

    # Check what's installed and upgrade
    if $helm_cmd list -n "${NAMESPACE}" | grep -q "monitoring-prometheus"; then
        echo "Upgrading Prometheus..."
        $helm_cmd upgrade monitoring-prometheus prometheus-community/kube-prometheus-stack \
            --namespace "${NAMESPACE}" \
            --reuse-values
    fi

    if $helm_cmd list -n "${NAMESPACE}" | grep -q "monitoring-loki"; then
        echo "Upgrading Loki..."
        $helm_cmd upgrade monitoring-loki grafana/loki \
            --namespace "${NAMESPACE}" \
            --reuse-values
    fi

    if $helm_cmd list -n "${NAMESPACE}" | grep -q "monitoring-tempo"; then
        echo "Upgrading Tempo..."
        $helm_cmd upgrade monitoring-tempo grafana/tempo \
            --namespace "${NAMESPACE}" \
            --reuse-values
    fi

    if $helm_cmd list -n "${NAMESPACE}" | grep -q "k8s-monitoring"; then
        echo "Upgrading k8s-monitoring..."
        $helm_cmd upgrade k8s-monitoring grafana/k8s-monitoring \
            --namespace "${NAMESPACE}" \
            --reuse-values
    fi

    echo -e "${GREEN}Upgrade complete${NC}"
}

# Main execution
main() {
    case $ACTION in
        install)
            install_all
            ;;
        uninstall)
            uninstall_all
            ;;
        verify)
            verify_installation
            ;;
        upgrade)
            upgrade_stack
            ;;
        *)
            echo -e "${RED}Unknown action: $ACTION${NC}"
            echo "Valid actions: install, uninstall, verify, upgrade"
            exit 1
            ;;
    esac
}

main
