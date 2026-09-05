#!/bin/bash
# kubeseal-box - generate Bitnami SealedSecrets from a declarative manifest.
# Runs inside the container. The workspace (your git repo) is mounted at /workspace,
# the cluster's sealed-secrets certificate at /cert/sealed-secrets-cert.pem.
set -euo pipefail

CERT="${KUBESEAL_CERT:-/cert/sealed-secrets-cert.pem}"
WORKSPACE="${KUBESEAL_WORKSPACE:-/workspace}"

usage() {
  cat <<'USAGE'
Usage: kubeseal-box <manifest.secrets.yaml>

Reads a manifest describing one or more Kubernetes Secrets and writes a
SealedSecret for each one to the path it declares. All paths in the manifest
(and the manifest path itself) are relative to the workspace root.

  docker run --rm \
    -v "$PWD:/workspace" \
    -v "$PWD/sealed-secrets-cert.pem:/cert/sealed-secrets-cert.pem:ro" \
    ghcr.io/albertsen96/kubeseal-box my-app.secrets.yaml

Manifest format:

  secrets:
    - namespace: postgresql
      name: postgresql-credentials
      path: apps/postgresql-credentials.sealed.yaml
      data:
        username: postgres                  # literal value
        ca.crt:
          fromFile: certs/ca.crt            # file contents, base64'd

    - namespace: keycloak
      name: keycloak-tls
      path: apps/keycloak-tls.sealed.yaml
      fromP12:                              # -> type: kubernetes.io/tls
        file: certs/keycloak.p12
        password: changeme

Environment:
  KUBESEAL_CERT       certificate path inside the container
                      (default: /cert/sealed-secrets-cert.pem)
USAGE
}

die() { echo "kubeseal-box: $*" >&2; exit 1; }
warn() { echo "kubeseal-box: $*" >&2; }

# yq prints the string "null" for missing scalars; treat that as absent.
yqv() { yq e "$1" "$INPUT"; }
is_null() { [ -z "$1" ] || [ "$1" = "null" ]; }

case "${1:-}" in
  ''|-h|--help) usage; [ -z "${1:-}" ] && exit 1 || exit 0 ;;
esac

INPUT="$1"

[ -f "$CERT" ] || die "certificate not found at $CERT
  Mount your cluster's sealed-secrets certificate, e.g.
    -v /path/to/sealed-secrets-cert.pem:/cert/sealed-secrets-cert.pem:ro
  Fetch it from a running cluster with:
    kubeseal --fetch-cert --controller-namespace kube-system > sealed-secrets-cert.pem"

[ -f "$INPUT" ] || die "manifest not found: $INPUT (paths are relative to the workspace root, mounted at $WORKSPACE)"

case "$(yq e '.secrets | type' "$INPUT")" in
  '!!seq') ;;
  '!!null') die "no 'secrets:' list found in $INPUT" ;;
  *) die "'secrets:' must be a list in $INPUT" ;;
esac

# Kubernetes restricts Secret data keys to this character set.
valid_key() { printf '%s' "$1" | grep -Eq '^[-._a-zA-Z0-9]+$'; }

TMPDIR_RUN=$(mktemp -d)
# The plaintext Secret is written here before sealing - never let it outlive the run.
trap 'rm -rf "$TMPDIR_RUN"' EXIT INT TERM

seal_entry() {
  local idx=$1
  local ns name out plain
  ns=$(yqv ".secrets[$idx].namespace")
  name=$(yqv ".secrets[$idx].name")
  out=$(yqv ".secrets[$idx].path")

  is_null "$ns" && { warn "secrets[$idx]: missing 'namespace'"; return 1; }
  is_null "$name" && { warn "secrets[$idx]: missing 'name'"; return 1; }
  is_null "$out" && { warn "secrets[$idx]: missing 'path'"; return 1; }

  plain="$TMPDIR_RUN/secret.yaml"

  if [ "$(yqv ".secrets[$idx].fromP12 != null")" = "true" ]; then
    write_tls_secret "$idx" "$ns" "$name" "$plain" || return 1
  elif [ "$(yqv ".secrets[$idx].data | type")" = '!!map' ]; then
    write_opaque_secret "$idx" "$ns" "$name" "$plain" || return 1
  else
    warn "$ns/$name: needs either a 'data:' map or a 'fromP12:' block"
    return 1
  fi

  mkdir -p "$(dirname "$out")"
  kubeseal --cert "$CERT" --format yaml < "$plain" > "$out"
  rm -f "$plain"
  echo "sealed $ns/$name -> $out"
}

write_tls_secret() {
  local idx=$1 ns=$2 name=$3 plain=$4
  local p12file p12pass crt_b64 key_b64
  p12file=$(yqv ".secrets[$idx].fromP12.file")
  p12pass=$(yqv ".secrets[$idx].fromP12.password")
  is_null "$p12pass" && p12pass=""

  if [ ! -f "$p12file" ]; then
    warn "$ns/$name: missing file: $p12file"
    return 1
  fi

  crt_b64=$(openssl pkcs12 -in "$p12file" -passin "pass:$p12pass" -clcerts -nokeys -nodes 2>/dev/null \
    | sed -n '/-----BEGIN/,/-----END/p' | base64 | tr -d '\n')
  if [ -z "$crt_b64" ]; then
    warn "$ns/$name: failed to extract certificate from $p12file (wrong password?)"
    return 1
  fi

  key_b64=$(openssl pkcs12 -in "$p12file" -passin "pass:$p12pass" -nocerts -nodes 2>/dev/null \
    | sed -n '/-----BEGIN/,/-----END/p' | base64 | tr -d '\n')
  if [ -z "$key_b64" ]; then
    warn "$ns/$name: failed to extract private key from $p12file"
    return 1
  fi

  {
    secret_header "$ns" "$name" "kubernetes.io/tls"
    echo "  tls.crt: $crt_b64"
    echo "  tls.key: $key_b64"
  } > "$plain"
}

write_opaque_secret() {
  local idx=$1 ns=$2 name=$3 plain=$4
  local nkeys j k vtype f v b64

  nkeys=$(yqv ".secrets[$idx].data | length")
  if [ "$nkeys" -eq 0 ]; then
    warn "$ns/$name: 'data:' is empty"
    return 1
  fi

  secret_header "$ns" "$name" "Opaque" > "$plain"

  # Indexed via to_entries so keys never have to be interpolated into a yq path.
  j=0
  while [ "$j" -lt "$nkeys" ]; do
    k=$(yqv ".secrets[$idx].data | to_entries | .[$j].key")
    vtype=$(yqv ".secrets[$idx].data | to_entries | .[$j].value | type")

    if ! valid_key "$k"; then
      warn "$ns/$name: invalid key '$k' - Kubernetes Secret keys may only contain [-._a-zA-Z0-9]"
      return 1
    fi

    case "$vtype" in
      '!!map')
        f=$(yqv ".secrets[$idx].data | to_entries | .[$j].value.fromFile")
        if is_null "$f"; then
          warn "$ns/$name: key '$k' is a map but has no 'fromFile:'"
          return 1
        fi
        if [ ! -f "$f" ]; then
          warn "$ns/$name: key '$k': missing file: $f"
          return 1
        fi
        b64=$(base64 < "$f" | tr -d '\n')
        ;;
      '!!null')
        warn "$ns/$name: key '$k' has no value"
        return 1
        ;;
      '!!seq')
        warn "$ns/$name: key '$k' is a list - expected a value or a 'fromFile:' map"
        return 1
        ;;
      *)
        v=$(yqv ".secrets[$idx].data | to_entries | .[$j].value")
        b64=$(printf '%s' "$v" | base64 | tr -d '\n')
        ;;
    esac

    echo "  $k: $b64" >> "$plain"
    j=$((j + 1))
  done
}

secret_header() {
  local ns=$1 name=$2 type=$3
  echo "apiVersion: v1"
  echo "kind: Secret"
  echo "metadata:"
  echo "  name: $name"
  echo "  namespace: $ns"
  echo "type: $type"
  echo "data:"
}

count=$(yq e '.secrets | length' "$INPUT")
[ "$count" -gt 0 ] || die "'secrets:' is empty in $INPUT"

FAILED=""
i=0
while [ "$i" -lt "$count" ]; do
  if ! seal_entry "$i"; then
    ns=$(yqv ".secrets[$i].namespace")
    name=$(yqv ".secrets[$i].name")
    if is_null "$name"; then
      FAILED="$FAILED secrets[$i]"
    else
      FAILED="$FAILED $ns/$name"
    fi
  fi
  i=$((i + 1))
done

if [ -n "$FAILED" ]; then
  echo "kubeseal-box: failed:$FAILED" >&2
  exit 1
fi
