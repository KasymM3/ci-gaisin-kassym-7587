#!/usr/bin/env bash
set -euo pipefail
umask 077

dnf install -y openssl
install -d -m 0755 /etc/rancher/k3s /var/lib/rancher/k3s/server/manifests
agent_secret=/etc/rancher/k3s/agent-shared-secret
if [[ ! -s "$agent_secret" ]]; then
    openssl rand -hex 32 > "$agent_secret"
fi
cat > /etc/rancher/k3s/config.yaml <<'YAML'
cluster-cidr: 10.42.0.0/16
service-cidr: 10.43.0.0/16
agent-token-file: /etc/rancher/k3s/agent-shared-secret
secrets-encryption: true
write-kubeconfig-mode: "0600"
disable:
  - servicelb
YAML

cat > /var/lib/rancher/k3s/server/manifests/traefik-nodeport.yaml <<YAML
apiVersion: helm.cattle.io/v1
kind: HelmChartConfig
metadata:
  name: traefik
  namespace: kube-system
spec:
  valuesContent: |-
    service:
      type: NodePort
    ports:
      web:
        nodePort: ${INGRESS_NODE_PORT}
YAML

installer=$(mktemp)
trap 'rm -f -- "$installer"' EXIT
curl -fsSL --retry 6 https://get.k3s.io -o "$installer"
INSTALL_K3S_VERSION="$K3S_VERSION" INSTALL_K3S_SKIP_SELINUX_RPM=true sh "$installer" server
timeout 300 bash -c 'until k3s kubectl get --raw=/readyz >/dev/null 2>&1; do sleep 5; done'

# Publish the CA-pinned agent token. AWS CLI reads it directly from the file.
for attempt in {1..20}; do
    if aws ssm put-parameter --name "$TOKEN_PARAMETER" --type SecureString --overwrite \
        --value file:///var/lib/rancher/k3s/server/agent-token >/dev/null; then
        exit 0
    fi
    sleep 5
done
exit 1
