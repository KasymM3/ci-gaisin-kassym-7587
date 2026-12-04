#!/usr/bin/env bash
set -euo pipefail
umask 077
cd "$(dirname "${BASH_SOURCE[0]}")/.."

if (( $# != 1 )); then
    printf 'Usage: %s <ECR image:tag or image@digest>\n' "$0" >&2
    exit 2
fi
image=$1
repository=$(terraform -chdir=terraform output -raw image_repository)
if [[ "$image" != "$repository":?* && "$image" != "$repository"@sha256:?* ]]; then
    printf 'Use a tagged image or digest from %s\n' "$repository" >&2
    exit 2
fi

tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
terraform -chdir=terraform output -json kubernetes_settings > "$tmp/settings.json"
mapfile -t settings < <(python3 -c '
import json
import sys

settings = json.load(open(sys.argv[1], encoding="utf-8"))
data = settings["config_map"]
if sys.argv[2]:
    data["DB_URL"] = data["DB_URL"].replace(data["DB_URL"].split("@")[1].split(":")[0], sys.argv[2], 1)
print(settings["project"])
print(data["AWS_DEFAULT_REGION"])
print(settings["secret_paths"]["db_password"])
print(settings["secret_paths"]["secret_key"])
print(json.dumps({"data": data}))
print(json.dumps([{"op": "replace", "path": "/spec/metrics/0/resource/target/averageUtilization",
                   "value": settings["hpa_cpu_target"]}]))
' "$tmp/settings.json" "${DB_HOST_OVERRIDE:-}")
(( ${#settings[@]} == 6 ))
namespace=${settings[0]}
namespace_flag=(--namespace "$namespace")

aws --region "${settings[1]}" ssm get-parameter --with-decryption --name "${settings[2]}" \
    --query Parameter.Value --output text > "$tmp/DB_PASSWORD"
aws --region "${settings[1]}" ssm get-parameter --with-decryption --name "${settings[3]}" \
    --query Parameter.Value --output text > "$tmp/SECRET_KEY"
# AWS CLI appends a newline. The application reads these environment variables verbatim.
python3 -c 'from pathlib import Path; import sys
for name in sys.argv[1:]:
    path = Path(name)
    path.write_bytes(path.read_bytes().removesuffix(b"\n"))' "$tmp/DB_PASSWORD" "$tmp/SECRET_KEY"

kubectl create namespace "$namespace" --dry-run=client -o yaml | kubectl apply -f -
secret_revision=$(kubectl "${namespace_flag[@]}" create secret generic campus-app --dry-run=client -o yaml \
    --from-file="$tmp/DB_PASSWORD" --from-file="$tmp/SECRET_KEY" |
    kubectl "${namespace_flag[@]}" apply --server-side -f - -o jsonpath='{.metadata.resourceVersion}')
config_revision=$(kubectl patch --local -f k8s/configmap.yaml --type merge -p "${settings[4]}" -o yaml |
    kubectl "${namespace_flag[@]}" apply -f - -o jsonpath='{.metadata.resourceVersion}')

kubectl "${namespace_flag[@]}" apply -f k8s/service.yaml -f k8s/ingress.yaml -f k8s/monitoring/
kubectl set image --local -f k8s/deployment.yaml "app=$image" -o yaml |
    kubectl patch --local -f - --type merge -o yaml \
        -p "{\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"campus/config-revision\":\"$config_revision-$secret_revision\"}}}}}" |
    kubectl "${namespace_flag[@]}" apply -f -
kubectl patch --local -f k8s/hpa.yaml --type json -p "${settings[5]}" -o yaml |
    kubectl "${namespace_flag[@]}" apply -f -
kubectl "${namespace_flag[@]}" rollout status deployment/campus-app --timeout=300s
