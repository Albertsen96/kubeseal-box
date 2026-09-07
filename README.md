# kubeseal-box

**Declarative, dockerized `kubeseal`.** Describe your Kubernetes secrets in one YAML manifest, run one command, and get a tree of [Bitnami SealedSecrets](https://github.com/bitnami-labs/sealed-secrets) written straight into your GitOps repo — without installing `kubeseal`, `yq` or `openssl` on your machine.

```bash
docker run --rm \
  -v "$PWD:/workspace" \
  -v "$PWD/sealed-secrets-cert.pem:/cert/sealed-secrets-cert.pem:ro" \
  ghcr.io/albertsen96/kubeseal-box my-app.secrets.yaml
```

Sealing happens entirely offline against the controller's public certificate. The container never talks to your cluster and holds no kubeconfig.

## Why

`kubeseal` seals one secret at a time, read from stdin, and expects you to have already built the `Secret` manifest yourself. In a GitOps repo you usually want the opposite: a list of secrets, each with its own namespace and output path, some of them built from files on disk. `kubeseal-box` adds exactly that layer and nothing else:

- **Batch** — many secrets per manifest, each written to the `path` it declares.
- **`fromFile`** — base64-encode a file's contents as a key in an `Opaque` secret.
- **`fromP12`** — unpack a PKCS#12 bundle into a ready-to-use `kubernetes.io/tls` secret.

## Get your certificate

Sealing needs the public certificate of the sealed-secrets controller running in your cluster:

```bash
kubeseal --fetch-cert --controller-namespace kube-system > sealed-secrets-cert.pem
```

The certificate is public — it is safe to commit — but it is specific to your cluster, which is why it is mounted rather than baked into the image.

## Usage

### With the wrapper

`seal.sh` finds your repo root, locates the certificate and mounts everything for you. It runs in Git Bash, WSL, Linux and macOS:

```bash
./seal.sh my-app.secrets.yaml
./seal.sh --cert ~/certs/prod.pem apps/db.secrets.yaml
./seal.sh --build examples/basic.secrets.yaml   # build the image locally instead of pulling
```

| Option | Meaning |
| --- | --- |
| `-c, --cert <path>` | Certificate to seal with. Defaults to `$KUBESEAL_CERT`, then `sealed-secrets-cert.pem` next to the manifest. |
| `-w, --workspace <path>` | Directory mounted as the workspace root. Defaults to the enclosing git repository. |
| `-i, --image <ref>` | Image to run. Defaults to `$KUBESEAL_BOX_IMAGE`, then `ghcr.io/albertsen96/kubeseal-box:latest`. |
| `-b, --build` | Build the image from this repo before running. |

### Without the wrapper

Any `docker run` works — see the snippet at the top. On Windows in PowerShell:

```powershell
docker run --rm `
  -v "${PWD}:/workspace" `
  -v "${PWD}\sealed-secrets-cert.pem:/cert/sealed-secrets-cert.pem:ro" `
  ghcr.io/albertsen96/kubeseal-box my-app.secrets.yaml
```

## Manifest reference

Every path — the manifest argument, `path`, `fromFile` and `fromP12.file` — is relative to the **workspace root**, i.e. whatever you mounted at `/workspace`. That way the `path` you write is exactly where the file lands in your repo.

```yaml
secrets:
  - namespace: <string>        # required
    name: <string>             # required
    path: <string>             # required - where the SealedSecret is written
    data:                      # either 'data' ...
      <key>: <value>           #   literal value, base64-encoded for you
      <key>:
        fromFile: <path>       #   file contents, base64-encoded whole
    fromP12:                   # ... or 'fromP12'
      file: <path>
      password: <string>
```

`data` produces `type: Opaque`. `fromP12` produces `type: kubernetes.io/tls` with `tls.crt` and `tls.key` extracted from the bundle. Keys must match Kubernetes' own rule for secret keys: `[-._a-zA-Z0-9]+`.

### Literal values

```yaml
secrets:
  - namespace: postgresql
    name: postgresql-credentials
    path: apps/postgresql-credentials.sealed.yaml
    data:
      username: postgres
      password: changeme
```

### A file as a key

```yaml
secrets:
  - namespace: keycloak
    name: keycloak-keystore
    path: apps/keycloak-keystore.sealed.yaml
    data:
      keystore.p12:
        fromFile: certs/keycloak.p12
      password: changeme
```

### PKCS#12 as a TLS secret

```yaml
secrets:
  - namespace: keycloak
    name: keycloak-tls
    path: apps/keycloak-tls.sealed.yaml
    fromP12:
      file: certs/keycloak.p12
      password: changeme
```

Runnable versions of all three live in [`examples/`](examples/), against a throwaway self-signed `example.p12` (password `changeme`):

```bash
./seal.sh --build --cert sealed-secrets-cert.pem examples/from-p12.secrets.yaml
```

## Keep your inputs out of git

The manifest contains your credentials **in plaintext**. Only the generated `*.sealed.yaml` is safe to commit. The convention this repo assumes:

```gitignore
*.secrets.yaml
*.p12
*.pfx
```

## Versioning

Trunk-based. `main` carries the next minor line; every released line lives on its own branch.

| Push to | Publishes | Git tag |
| --- | --- | --- |
| `main` | `0.2.4-prerelease`, `main`, `sha-…` | none |
| `release/0.1` | `0.1.2`, `0.1`, and `latest`&nbsp;† | `0.1.2` |
| a pull request | nothing — builds only | none |

- The minor line `main` builds comes from the [`VERSION`](VERSION) file. Its patch counter is the number of commits since `VERSION` last changed, so it restarts at `0` on every bump.
- On a `release/M.N` branch the patch is the highest already-released patch on that line, plus one — fix a bug on `0.1` and you simply get `0.1.3`. Cutting the branch from an existing tag reuses that version rather than burning a number.
- † `latest` moves only when the new version is the highest released so far, so patching an old line never drags `latest` backwards.
- The git tag is pushed only after the image is published, so a tag never points at a release that failed to ship.

To pin: `0.1.2` for one exact build, `0.1` to follow that line's fixes, `latest` for the newest release. `main` and `*-prerelease` are untested trunk builds — don't depend on them.

## What's in the image

`alpine:3.20` with pinned [`kubeseal`](https://github.com/bitnami-labs/sealed-secrets) 0.38.4, [`yq`](https://github.com/mikefarah/yq) 4.44.3 and `openssl`. Built for `linux/amd64` and `linux/arm64`. No `kubectl`, no kubeconfig, no network access needed at runtime.

Override the pins at build time:

```bash
docker build --build-arg KUBESEAL_VERSION=0.27.0 -t kubeseal-box:custom .
```

## License

MIT — see [LICENSE](LICENSE).
