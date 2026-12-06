#!/usr/bin/env bash
set -euo pipefail
umask 077
cd "$(dirname "${BASH_SOURCE[0]}")/.."

if (( $# != 1 )); then
    printf 'Usage: %s <ECR image:tag or image@digest>\n' "$0" >&2
    exit 2
fi
image=$1
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
settings_file=${KUBERNETES_SETTINGS_FILE:-"$tmp/settings.json"}
if [[ -z "${KUBERNETES_SETTINGS_FILE:-}" ]]; then
    terraform -chdir=terraform output -json kubernetes_settings > "$settings_file"
fi
repository=$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["image_repository"])' "$settings_file")
if [[ "$image" != "$repository":?* && "$image" != "$repository"@sha256:?* ]]; then
    printf 'Use a tagged image or digest from %s\n' "$repository" >&2
    exit 2
fi

revision=${GIT_SHA:-}
if [[ -z "$revision" && "$image" =~ :([[:xdigit:]]{40})$ ]]; then
    revision=${BASH_REMATCH[1]}
fi
mapfile -t settings < <(python3 -c '
import json
import sys

settings = json.load(open(sys.argv[1], encoding="utf-8"))
data = settings["config_map"]
if sys.argv[2]:
    data["DB_URL"] = data["DB_URL"].replace(data["DB_URL"].split("@")[1].split(":")[0], sys.argv[2], 1)
if sys.argv[3]:
    data["GIT_SHA"] = sys.argv[3]
    data["APP_VERSION"] = sys.argv[3][:12]
print(settings["project"])
print(data["AWS_DEFAULT_REGION"])
print(settings["secret_paths"]["db_password"])
print(settings["secret_paths"]["secret_key"])
print(json.dumps({"data": data}))
print(json.dumps([{"op": "replace", "path": "/spec/metrics/0/resource/target/averageUtilization",
                   "value": settings["hpa_cpu_target"]}]))
' "$settings_file" "${DB_HOST_OVERRIDE:-}" "$revision")
(( ${#settings[@]} == 6 ))
namespace=${settings[0]}
namespace_flag=(--namespace "$namespace")
deployment=${K8S_DEPLOYMENT:-podcast-app}

verify_release() {
    if [[ -z "${APP_URL:-}" ]]; then
        return
    fi
    if [[ -z "$revision" ]]; then
        printf 'Set GIT_SHA to verify the release over HTTPS.\n' >&2
        return 1
    fi
    local -a tls_options=()
    local ready info attempt
    if [[ -n "${APP_CA_CERT:-}" ]]; then
        tls_options=(--cacert "$APP_CA_CERT")
    fi
    for attempt in {1..12}; do
        if ready=$(curl -fsS --max-time 5 "${tls_options[@]}" "${APP_URL%/}/readyz") &&
            info=$(curl -fsS --max-time 5 "${tls_options[@]}" "${APP_URL%/}/info") &&
            python3 -c '
import json
import sys
assert json.loads(sys.argv[1])["ready"] is True
assert json.loads(sys.argv[2])["git_sha"] == sys.argv[3]
' "$ready" "$info" "$revision"; then
            printf 'HTTPS /readyz: %s\nHTTPS /info: %s\n' "$ready" "$info"
            return
        fi
        sleep 4
    done
    printf 'HTTPS verification failed for %s.\n' "$revision" >&2
    return 1
}

rollback() {
    local status=$1
    trap - ERR
    if [[ -z "$previous_revision" ]]; then
        printf 'First deployment failed. No previous revision is available.\n' >&2
        exit "$status"
    fi
    printf 'Deployment failed. Restoring revision %s (%s).\n' "$previous_revision" "$previous_image" >&2
    if [[ -s "$tmp/config-backup.json" ]]; then
        if ! kubectl "${namespace_flag[@]}" patch configmap "$deployment" --type=json \
            --patch-file "$tmp/config-backup.json"; then
            printf 'Could not restore the previous ConfigMap.\n' >&2
        fi
    fi
    if kubectl "${namespace_flag[@]}" rollout undo "deployment/$deployment" --to-revision="$previous_revision" &&
        kubectl "${namespace_flag[@]}" rollout status "deployment/$deployment" --timeout=300s; then
        printf 'Rollback completed. Previous image: %s\n' "$previous_image" >&2
    else
        printf 'Rollback did not finish successfully.\n' >&2
    fi
    exit "$status"
}

kubectl create namespace "$namespace" --dry-run=client -o yaml | kubectl apply -f -
aws ssm get-parameter --region "${settings[1]}" --name "${settings[2]}" --with-decryption \
    --query Parameter.Value --output text > "$tmp/DB_PASSWORD"
aws ssm get-parameter --region "${settings[1]}" --name "${settings[3]}" --with-decryption \
    --query Parameter.Value --output text > "$tmp/SECRET_KEY"
previous_revision=$(kubectl "${namespace_flag[@]}" get "deployment/$deployment" --ignore-not-found \
    -o jsonpath='{.metadata.annotations.deployment\.kubernetes\.io/revision}')
previous_image=$(kubectl "${namespace_flag[@]}" get "deployment/$deployment" --ignore-not-found \
    -o jsonpath='{.spec.template.spec.containers[?(@.name=="app")].image}')
if [[ -n "$previous_revision" ]]; then
    printf 'Current revision: %s (%s)\n' "$previous_revision" "$previous_image"
    kubectl "${namespace_flag[@]}" get configmap "$deployment" -o json |
        python3 -c 'import json, sys; print(json.dumps([{"op": "replace", "path": "/data",
            "value": json.load(sys.stdin)["data"]}]))' > "$tmp/config-backup.json"
fi
trap 'rollback "$?"' ERR
secret_revision=$(kubectl "${namespace_flag[@]}" create secret generic podcast-app --dry-run=client -o yaml \
    --from-file="$tmp/DB_PASSWORD" --from-file="$tmp/SECRET_KEY" |
    kubectl "${namespace_flag[@]}" apply --server-side -f - -o jsonpath='{.metadata.resourceVersion}')
config_revision=$(kubectl patch --local -f k8s/configmap.yaml --type merge -p "${settings[4]}" -o yaml |
    kubectl "${namespace_flag[@]}" apply -f - -o jsonpath='{.metadata.resourceVersion}')

kubectl "${namespace_flag[@]}" apply -f k8s/service.yaml -f k8s/ingress.yaml -f k8s/monitoring/
kubectl set image --local -f k8s/deployment.yaml "app=$image" "stage-secrets=$image" -o yaml |
    kubectl patch --local -f - --type merge -o yaml \
        -p "{\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"campus/config-revision\":\"$config_revision-$secret_revision\"}}}}}" |
    kubectl "${namespace_flag[@]}" apply -f -
kubectl patch --local -f k8s/hpa.yaml --type json -p "${settings[5]}" -o yaml |
    kubectl "${namespace_flag[@]}" apply -f -
kubectl "${namespace_flag[@]}" rollout status "deployment/$deployment" --timeout=300s
verify_release
trap - ERR
