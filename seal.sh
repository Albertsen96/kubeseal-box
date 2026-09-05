#!/usr/bin/env bash
# kubeseal-box - host wrapper. Works in Git Bash, WSL, Linux and macOS.
#
#   ./seal.sh my-app.secrets.yaml
#   ./seal.sh --cert ~/certs/prod.pem apps/db.secrets.yaml
#   ./seal.sh --build examples/basic.secrets.yaml     # build the image from this repo first
set -euo pipefail

IMAGE="${KUBESEAL_BOX_IMAGE:-ghcr.io/albertsen96/kubeseal-box:latest}"
CERT="${KUBESEAL_CERT:-}"
WORKSPACE=""
BUILD=0

usage() {
  cat <<'USAGE'
Usage: seal.sh [options] <manifest.secrets.yaml>

Options:
  -c, --cert <path>       sealed-secrets certificate
                          (default: $KUBESEAL_CERT, else ./sealed-secrets-cert.pem)
  -w, --workspace <path>  directory mounted as the workspace root; all paths in the
                          manifest are relative to it
                          (default: the enclosing git repository, else the current directory)
  -i, --image <ref>       image to run (default: $KUBESEAL_BOX_IMAGE, else ghcr.io/albertsen96/kubeseal-box:latest)
  -b, --build             build the image from this repo instead of pulling
  -h, --help              show this help
USAGE
}

die() { echo "seal.sh: $*" >&2; exit 1; }

MANIFEST=""
while [ $# -gt 0 ]; do
  case "$1" in
    -c|--cert)      CERT="${2:-}"; shift 2 ;;
    -w|--workspace) WORKSPACE="${2:-}"; shift 2 ;;
    -i|--image)     IMAGE="${2:-}"; shift 2 ;;
    -b|--build)     BUILD=1; shift ;;
    -h|--help)      usage; exit 0 ;;
    -*)             die "unknown option: $1" ;;
    *)              [ -n "$MANIFEST" ] && die "unexpected argument: $1"; MANIFEST="$1"; shift ;;
  esac
done

[ -n "$MANIFEST" ] || { usage; exit 1; }
[ -f "$MANIFEST" ] || die "manifest not found: $MANIFEST"

command -v docker >/dev/null 2>&1 || die "docker not found on PATH"

# Workspace root: the git repo the manifest lives in, unless told otherwise.
if [ -z "$WORKSPACE" ]; then
  WORKSPACE=$(git -C "$(dirname "$MANIFEST")" rev-parse --show-toplevel 2>/dev/null || pwd)
fi
[ -d "$WORKSPACE" ] || die "workspace not found: $WORKSPACE"

# Certificate: explicit, else $KUBESEAL_CERT, else next to the manifest, else in the workspace root.
if [ -z "$CERT" ]; then
  for candidate in \
    "$(dirname "$MANIFEST")/sealed-secrets-cert.pem" \
    "./sealed-secrets-cert.pem" \
    "$WORKSPACE/sealed-secrets-cert.pem"; do
    if [ -f "$candidate" ]; then CERT="$candidate"; break; fi
  done
fi
[ -n "$CERT" ] || die "no certificate found. Pass --cert <path>, or put sealed-secrets-cert.pem next to the manifest.
  Fetch it from your cluster with:
    kubeseal --fetch-cert --controller-namespace kube-system > sealed-secrets-cert.pem"
[ -f "$CERT" ] || die "certificate not found: $CERT"

abspath() { (cd "$(dirname "$1")" && printf '%s/%s\n' "$(pwd)" "$(basename "$1")"); }

# Git Bash hands docker MSYS paths (/c/..., /tmp/...) that Docker Desktop cannot resolve.
# cygpath -m turns them into C:/... . A no-op on Linux, macOS and WSL.
hostpath() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s\n' "$1"; fi
}

WORKSPACE_ABS=$(cd "$WORKSPACE" && pwd)
CERT_ABS=$(abspath "$CERT")
MANIFEST_ABS=$(abspath "$MANIFEST")

# The container sees the workspace at /workspace, so the manifest path must be relative to it.
case "$MANIFEST_ABS" in
  "$WORKSPACE_ABS"/*) MANIFEST_REL="${MANIFEST_ABS#"$WORKSPACE_ABS"/}" ;;
  *) die "manifest is outside the workspace ($WORKSPACE_ABS): $MANIFEST_ABS" ;;
esac

if [ "$BUILD" -eq 1 ]; then
  REPO_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
  IMAGE="kubeseal-box:local"
  MSYS_NO_PATHCONV=1 docker build -t "$IMAGE" "$(hostpath "$REPO_DIR")"
fi

# MSYS_NO_PATHCONV stops Git Bash from rewriting the container-side /workspace and /cert.
MSYS_NO_PATHCONV=1 exec docker run --rm \
  -v "$(hostpath "$WORKSPACE_ABS"):/workspace" \
  -v "$(hostpath "$CERT_ABS"):/cert/sealed-secrets-cert.pem:ro" \
  "$IMAGE" "$MANIFEST_REL"
