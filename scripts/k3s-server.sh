#!/usr/bin/env bash
set -euo pipefail
umask 077

read_ssm_secret() {
    local name=$1 value attempt
    for attempt in {1..20}; do
        if value=$(aws ssm get-parameter --name "$name" --with-decryption \
            --query Parameter.Value --output text 2>/dev/null) && [[ -n "$value" ]]; then
            printf '%s' "$value"
            return
        fi
        sleep 5
    done
    printf 'Failed to read SSM parameter %s\n' "$name" >&2
    return 1
}

install -d -m 0755 /etc/rancher/k3s /var/lib/rancher/k3s/server/manifests
agent_secret=/etc/rancher/k3s/agent-shared-secret
token=$(read_ssm_secret "$TOKEN_PARAMETER")
# Reuse the credential if a previous server has already published the CA hash.
if [[ "$token" == K10*::node:* ]]; then
    token=${token#*::node:}
fi
[[ "$token" =~ ^node-[[:alnum:]]{64}$ ]]
printf '%s' "$token" > "$agent_secret"
unset token

metadata_token=$(curl -fsS --retry 5 -X PUT -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' \
    http://169.254.169.254/latest/api/token)
zone=$(curl -fsS --retry 5 -H "X-aws-ec2-metadata-token: $metadata_token" \
    http://169.254.169.254/latest/meta-data/placement/availability-zone)
cat > /etc/rancher/k3s/config.yaml <<YAML
advertise-address: "$SERVER_IP"
tls-san:
  - "$SERVER_IP"
node-label:
  - "topology.kubernetes.io/zone=$zone"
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
      spec:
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
        break
    fi
    if (( attempt == 20 )); then
        exit 1
    fi
    sleep 5
done
