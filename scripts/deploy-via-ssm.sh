#!/usr/bin/env bash
set -euo pipefail
umask 077
cd "$(dirname "${BASH_SOURCE[0]}")/.."

if (( $# != 1 )); then
    printf 'Usage: %s <ECR image@digest>\n' "$0" >&2
    exit 2
fi
: "${APP_URL:?}" "${ALB_CERTIFICATE_PEM:?}" "${KUBERNETES_SETTINGS:?}"
: "${GITHUB_SHA:?}" "${K3S_SERVER_INSTANCE_ID:?}" "${K8S_DEPLOYMENT:?}" "${RESOURCE_PREFIX:?}"
export RELEASE_IMAGE=$1

tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
printf '%s\n' "$KUBERNETES_SETTINGS" > "$tmp/settings.json"
printf '%s\n' "$ALB_CERTIFICATE_PEM" > "$tmp/alb.crt"
tar -czf "$tmp/release.tar.gz" scripts/deploy.sh k8s -C "$tmp" settings.json alb.crt

python3 - "$tmp" > "$tmp/parameters.json" <<'PY'
import base64
import json
import os
import shlex
import sys
from pathlib import Path

directory = Path(sys.argv[1])
settings = json.loads((directory / "settings.json").read_text(encoding="utf-8"))
if settings["project"] != os.environ["RESOURCE_PREFIX"]:
    sys.exit("Kubernetes settings do not match RESOURCE_PREFIX.")
bundle = base64.b64encode((directory / "release.tar.gz").read_bytes()).decode("ascii")
commands = [
    "set -eu",
    "umask 077",
    "exec 9>/run/lock/podcast-deploy.lock",
    "flock -w 30 9",
    'work=$(mktemp -d)',
    'trap \'rm -rf -- "$work"\' EXIT',
    'cd "$work"',
    f"printf '%s' {shlex.quote(bundle)} | base64 -d | tar -xz",
    'export KUBECONFIG=/etc/rancher/k3s/k3s.yaml',
    'export KUBERNETES_SETTINGS_FILE="$work/settings.json" APP_CA_CERT="$work/alb.crt"',
]
for name in ("APP_URL", "GITHUB_SHA", "K8S_DEPLOYMENT"):
    destination = "GIT_SHA" if name == "GITHUB_SHA" else name
    commands.append(f"export {destination}={shlex.quote(os.environ[name])}")
commands.append(f"bash scripts/deploy.sh {shlex.quote(os.environ['RELEASE_IMAGE'])}")
print(json.dumps({"commands": commands, "executionTimeout": ["1000"]}))
PY

command_id=$(aws ssm send-command --instance-ids "$K3S_SERVER_INSTANCE_ID" \
    --document-name AWS-RunShellScript --comment "Deploy Podcast episodes $GITHUB_SHA" \
    --timeout-seconds 60 --parameters "file://$tmp/parameters.json" \
    --query 'Command.CommandId' --output text)
printf 'SSM command %s\n' "$command_id"

deadline=$((SECONDS + 1100))
last_status=
while (( SECONDS < deadline )); do
    if aws ssm get-command-invocation --command-id "$command_id" --instance-id "$K3S_SERVER_INSTANCE_ID" \
        --output json > "$tmp/result.json" 2> "$tmp/error"; then
        status=$(jq -r '.Status' "$tmp/result.json")
        if [[ "$last_status" != "$status" ]]; then
            printf 'SSM status: %s\n' "$status"
            last_status=$status
        fi
        case "$status" in
            Pending|InProgress|Delayed|Cancelling) ;;
            *)
                jq -r '.StandardOutputContent' "$tmp/result.json"
                jq -r '.StandardErrorContent' "$tmp/result.json" >&2
                [[ "$status" == Success ]]
                exit
                ;;
        esac
    elif ! grep -q InvocationDoesNotExist "$tmp/error"; then
        cat "$tmp/error" >&2
        exit 1
    fi
    sleep 8
done
printf 'Timed out waiting for SSM command %s\n' "$command_id" >&2
exit 1
