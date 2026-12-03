#!/usr/bin/env bash
# deploy-demo.sh: deploy an image of petclinic-rest to the local k3d cluster "sonar".
#
# Usage: scripts/deploy-demo.sh [--apply] [--skip-gate] IMAGE
#
#   IMAGE        Image with a tag or a digest, for example petclinic-rest:dev
#                or ghcr.io/<org>/petclinic-rest:v1.0.0
#   --apply      Make the changes. Without it, the script only prints what it would do.
#   --skip-gate  Do not check the quality gate of master before the deploy.
#
# Environment:
#   KUBECTL       kubectl command. Default: kubectl
#   KUBE_CONTEXT  Context of the cluster. Default: k3d-sonar
#   K3D_CLUSTER   Name of the k3d cluster. Default: sonar
#   DEMO_PORT     Local port for the port-forward line. Default: 38473
#   SONAR_TOKEN   For the quality gate check. See scripts/release-gate.sh.
#
# The script changes only the namespace petclinic-demo.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/.." && pwd)"
kubectl_bin="${KUBECTL:-kubectl}"
kube_context="${KUBE_CONTEXT:-k3d-sonar}"
k3d_cluster="${K3D_CLUSTER:-sonar}"
demo_port="${DEMO_PORT:-38473}"
namespace="petclinic-demo"
deployment="petclinic-rest"

apply=false
skip_gate=false
image=""

usage() {
  sed -n '2,18s/^# \{0,1\}//p' "$0"
}

error() {
  local message="$1"
  echo "deploy-demo: ${message}" >&2
}

kube() {
  "$kubectl_bin" --context "$kube_context" "$@"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --apply)
      apply=true
      shift
      ;;
    --skip-gate)
      skip_gate=true
      shift
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    -*)
      error "unknown option: $1"
      usage >&2
      exit 2
      ;;
    *)
      if [[ -n "$image" ]]; then
        error "give one image only."
        exit 2
      fi
      image="$1"
      shift
      ;;
  esac
done

if [[ -z "$image" ]]; then
  error "give the image to deploy."
  usage >&2
  exit 2
fi
# The script writes the image into YAML. Allow only the characters of an image reference.
if [[ ! "$image" =~ ^[A-Za-z0-9._/:@-]+$ ]]; then
  error "the image has characters that an image reference cannot have: ${image}"
  exit 2
fi

# Split the image into a name and a tag or a digest, for the kustomize images entry.
image_name=""
image_tag=""
image_digest=""
if [[ "$image" == *@* ]]; then
  image_name="${image%%@*}"
  image_digest="${image#*@}"
elif [[ "${image##*/}" == *:* ]]; then
  image_name="${image%:*}"
  image_tag="${image##*:}"
else
  error "the image needs a tag or a digest, for example petclinic-rest:dev."
  exit 2
fi

# A local image goes into the cluster with "k3d image import". Else the cluster pulls it.
image_id=""
if docker image inspect "$image" >/dev/null 2>&1; then
  image_id="$(docker image inspect --format '{{.Id}}' "$image")"
fi

# Write an overlay that sets the image, so that deploy/demo stays unchanged.
overlay_dir="$(mktemp -d)"
trap 'rm -rf "$overlay_dir"' EXIT
cp -R "$repo_root/deploy/demo" "$overlay_dir/base"
{
  echo "apiVersion: kustomize.config.k8s.io/v1beta1"
  echo "kind: Kustomization"
  echo "resources:"
  echo "  - base"
  echo "images:"
  echo "  - name: petclinic-rest"
  echo "    newName: ${image_name}"
  if [[ -n "$image_digest" ]]; then
    echo "    digest: ${image_digest}"
  else
    echo "    newTag: ${image_tag}"
  fi
  # A local image can change under the same tag. The image ID in the pod template starts a new rollout.
  if [[ -n "$image_id" ]]; then
    echo "patches:"
    echo "  - target:"
    echo "      kind: Deployment"
    echo "      name: ${deployment}"
    echo "    patch: |-"
    echo "      - op: add"
    echo "        path: /spec/template/metadata/annotations"
    echo "        value:"
    echo "          petclinic-demo/image-id: \"${image_id}\""
  fi
} >"$overlay_dir/kustomization.yaml"
rendered_image="$(kube kustomize "$overlay_dir" | sed -n 's/^ *image: //p')"

if [[ "$skip_gate" == true ]]; then
  gate_step="Skip the quality gate check (--skip-gate)."
else
  gate_step="Check the quality gate of master: scripts/release-gate.sh"
fi
if [[ -n "$image_id" ]]; then
  import_step="Import the local image: k3d image import ${image} -c ${k3d_cluster}"
else
  import_step="The image is not in local Docker. The cluster pulls ${image}."
fi

echo "Deploy ${image} to namespace ${namespace}, context ${kube_context}."
echo "  1. ${gate_step}"
echo "  2. ${import_step}"
echo "  3. Apply deploy/demo with image ${rendered_image}: ${kubectl_bin} --context ${kube_context} apply -k <overlay>"
echo "  4. Wait for the rollout: ${kubectl_bin} --context ${kube_context} -n ${namespace} rollout status deployment/${deployment}"

if [[ "$apply" != true ]]; then
  echo "Dry run. Nothing changed. Add --apply to make the changes."
  exit 0
fi

if [[ "$skip_gate" != true ]]; then
  "$script_dir/release-gate.sh" --branch master
fi

# Stop when the context does not point at the k3d cluster with this name.
if ! kube get node "k3d-${k3d_cluster}-server-0" >/dev/null; then
  error "context ${kube_context} does not reach k3d cluster ${k3d_cluster}. Nothing changed."
  exit 1
fi

if [[ -n "$image_id" ]]; then
  k3d image import "$image" -c "$k3d_cluster"
else
  echo "The image is not local. If ${image} is private, run 'docker pull ${image}' first, then run this script again."
fi

kube apply -k "$overlay_dir"
if ! kube -n "$namespace" rollout status "deployment/${deployment}" --timeout=180s; then
  error "the rollout did not finish. Look at: ${kubectl_bin} --context ${kube_context} -n ${namespace} describe pods"
  exit 1
fi

echo
echo "The demo app runs. To reach it, run:"
echo "  ${kubectl_bin} --context ${kube_context} -n ${namespace} port-forward svc/${deployment} ${demo_port}:9966"
echo "Then open http://localhost:${demo_port}/petclinic/ or http://localhost:${demo_port}/petclinic/api/vets"
