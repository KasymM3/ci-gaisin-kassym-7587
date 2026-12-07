#!/usr/bin/env bash
set -euo pipefail
: "$RESOURCE_PREFIX" "$AWS_DEFAULT_REGION" "$DB_PRIMARY" "$DB_REPLICA"
cd "$(dirname "$0")"
namespace="$RESOURCE_PREFIX-monitoring"
manifest_dir=$(mktemp -d)
trap 'rm -rf -- "$manifest_dir"' EXIT

for template in workloads.yaml prometheus.yml fluent-bit.conf; do
    sed -e "s/@PROJECT@/$RESOURCE_PREFIX/g" -e "s/@REGION@/$AWS_DEFAULT_REGION/g" \
        -e "s/@DB_PRIMARY@/$DB_PRIMARY/g" -e "s/@DB_REPLICA@/$DB_REPLICA/g" \
        "$template" > "$manifest_dir/$template"
done

for ((attempt=0; attempt<75; attempt++)); do
    if kubectl get nodes -l campus-worker=true --request-timeout=5s --no-headers 2>/dev/null |
        awk '$2 == "Ready" {found=1} END {exit !found}'; then
        break
    fi
    sleep 5
done
kubectl wait node -l campus-worker=true --for=condition=Ready --timeout=20s
kubectl create namespace "$namespace" --dry-run=client -o yaml | kubectl apply -f -
kubectl create namespace "$RESOURCE_PREFIX" --dry-run=client -o yaml | kubectl apply -f -

configmap() {
    local name=$1
    shift
    kubectl -n "$namespace" create configmap "$name" "$@" --dry-run=client -o yaml | kubectl apply -f -
}
configmap prometheus --from-file="$manifest_dir/prometheus.yml"
configmap fluent-bit --from-file="$manifest_dir/fluent-bit.conf" --from-file=podcast-parsers.conf
configmap grafana-datasource --from-file=datasource.yml
configmap grafana-dashboard-provider --from-file=dashboard-provider.yml
configmap grafana-dashboards --from-file=operations.json

# Restart only workloads whose mounted process configuration has changed.
checksum() {
    for file in "$@"; do
        sha256sum < "$file"
    done | sha256sum | cut -d' ' -f1
}
prometheus_sha=$(checksum "$manifest_dir/prometheus.yml")
grafana_sha=$(checksum datasource.yml dashboard-provider.yml)
fluent_bit_sha=$(checksum "$manifest_dir/fluent-bit.conf" podcast-parsers.conf)
sed -e "s/@PROMETHEUS_SHA@/$prometheus_sha/g" -e "s/@GRAFANA_SHA@/$grafana_sha/g" \
    -e "s/@FLUENT_BIT_SHA@/$fluent_bit_sha/g" "$manifest_dir/workloads.yaml" | kubectl apply -f -

for workload in deployment/prometheus deployment/kube-state-metrics deployment/grafana daemonset/fluent-bit; do
    kubectl -n "$namespace" rollout status "$workload" --timeout=300s
done
