#!/usr/bin/env bash
set -euo pipefail
umask 077

install -d -m 0755 /etc/rancher/k3s /usr/local/libexec/k3s
token_path=/etc/rancher/k3s/agent-token
token_ready=false
for attempt in {1..120}; do
    token=$(aws ssm get-parameter --name "$TOKEN_PARAMETER" --with-decryption \
        --query Parameter.Value --output text 2>/dev/null) || token=
    # The parameter can still contain the former server's CA hash during replacement.
    if [[ "$token" =~ ^K10([0-9a-f]{64})::node: ]] &&
        ca_digest=$(curl -fkSs --max-time 5 "$K3S_URL/cacerts" 2>/dev/null | sha256sum) &&
        [[ "${ca_digest%% *}" == "${BASH_REMATCH[1]}" ]]; then
        printf '%s\n' "$token" > "$token_path"
        token_ready=true
        break
    fi
    sleep 5
done
unset token
if [[ "$token_ready" != true ]]; then
    printf 'No secure token matches the k3s server CA at %s\n' "$K3S_URL" >&2
    exit 1
fi

metadata_token=$(curl -fsS --retry 5 -X PUT -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' \
    http://169.254.169.254/latest/api/token)
zone=$(curl -fsS --retry 5 -H "X-aws-ec2-metadata-token: $metadata_token" \
    http://169.254.169.254/latest/meta-data/placement/availability-zone)

cat > /etc/rancher/k3s/config.yaml <<YAML
server: "$K3S_URL"
token-file: "$token_path"
with-node-id: true
node-label:
  - "topology.kubernetes.io/zone=$zone"
  - "campus-worker=true"
kubelet-arg:
  - image-credential-provider-config=/etc/rancher/k3s/ecr-credentials.yaml
  - image-credential-provider-bin-dir=/usr/local/libexec/k3s
YAML

cat > /etc/rancher/k3s/ecr-credentials.yaml <<YAML
apiVersion: kubelet.config.k8s.io/v1
kind: CredentialProviderConfig
providers:
  - name: ecr
    matchImages:
      - "*.dkr.ecr.$AWS_DEFAULT_REGION.amazonaws.com"
    defaultCacheDuration: 4h
    apiVersion: credentialprovider.kubelet.k8s.io/v1
    args:
      - "$AWS_DEFAULT_REGION"
YAML

cat > /usr/local/libexec/k3s/ecr <<'PYTHON'
#!/usr/bin/python3
import base64
import json
import subprocess
import sys

registry = json.load(sys.stdin)["image"].split("/", 1)[0]
token = subprocess.check_output([
    "/usr/bin/aws", "ecr", "get-authorization-token",
    "--region", sys.argv[1], "--query", "authorizationData[0].authorizationToken",
    "--output", "text",
], text=True)
user, password = base64.b64decode(token).decode().split(":", 1)
json.dump({
    "apiVersion": "credentialprovider.kubelet.k8s.io/v1",
    "kind": "CredentialProviderResponse",
    "cacheKeyType": "Registry",
    "auth": {registry: {"username": user, "password": password}},
}, sys.stdout)
PYTHON
chmod 0700 /usr/local/libexec/k3s/ecr

installer=$(mktemp)
trap 'rm -f -- "$installer"' EXIT
curl -fsSL --retry 6 https://get.k3s.io -o "$installer"
INSTALL_K3S_VERSION="$K3S_VERSION" INSTALL_K3S_SKIP_SELINUX_RPM=true sh "$installer" agent
