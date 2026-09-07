# kubeseal-box

Describe your Kubernetes secrets in one YAML file, run one command, and get [Bitnami SealedSecrets](https://github.com/bitnami-labs/sealed-secrets) written straight into your GitOps repo. `kubeseal`, `yq` and `openssl` live in the container, so there is nothing to install.

```bash
docker run --rm \
  -v "$PWD:/workspace" \
  -v "$PWD/sealed-secrets-cert.pem:/cert/sealed-secrets-cert.pem:ro" \
  ghcr.io/albertsen96/kubeseal-box my-app.secrets.yaml
```

Sealing is offline: the container encrypts against the controller's public certificate and never talks to your cluster.

## 1. Get your certificate

```bash
kubeseal --fetch-cert --controller-namespace kube-system > sealed-secrets-cert.pem
```

Keep it next to your manifest. It is a public key, so it is safe to commit.

## 2. Write a manifest

Every path — `path`, `fromFile`, `fromP12.file`, and the manifest argument itself — is relative to the **workspace root**, the directory you mount at `/workspace`. `seal.sh` mounts your git repository root, so the `path` you write is exactly where the file lands.

### A plain secret

```yaml
secrets:
  - namespace: postgresql
    name: postgresql-credentials
    path: 05-shared-services/apps/postgresql-credentials.sealed.yaml
    data:
      username: postgres
      password: changeme
```

### A file as a key

`fromFile` base64-encodes the whole file into that key.

```yaml
secrets:
  - namespace: keycloak
    name: keycloak-keystore
    path: 05-shared-services/apps/keycloak-keystore.sealed.yaml
    data:
      keystore.p12:
        fromFile: certs/keycloak.p12
      password: changeme
```

### A PKCS#12 bundle as a TLS secret

`fromP12` unpacks the certificate and private key into a `kubernetes.io/tls` secret an Ingress can reference directly. No `data` block needed.

```yaml
secrets:
  - namespace: keycloak
    name: keycloak-tls-from-p12
    path: 05-shared-services/apps/keycloak-tls-from-p12.sealed.yaml
    fromP12:
      file: certs/keycloak.p12
      password: changeme
```

### Several secrets at once

`secrets` is a list, so one file can seal as many as you like in a single run.

```yaml
secrets:
  - namespace: postgresql
    name: postgresql-credentials
    path: 05-shared-services/apps/postgresql-credentials.sealed.yaml
    data:
      username: postgres
      password: changeme
  - namespace: keycloak
    name: keycloak-admin
    path: 05-shared-services/apps/keycloak-admin.sealed.yaml
    data:
      username: admin
      password: changeme
```

## 3. Seal it

```bash
./seal.sh my-app.secrets.yaml
```

`seal.sh` finds your repository root, locates the certificate and mounts everything for you. It runs in Git Bash, WSL, Linux and macOS.

| Option | Meaning |
| --- | --- |
| `-c, --cert <path>` | Certificate to seal with. Defaults to `$KUBESEAL_CERT`, then `sealed-secrets-cert.pem` next to the manifest. |
| `-w, --workspace <path>` | Directory mounted as the workspace root. Defaults to the enclosing git repository. |
| `-i, --image <ref>` | Image to run. Defaults to `$KUBESEAL_BOX_IMAGE`, then `ghcr.io/albertsen96/kubeseal-box:latest`. |
| `-b, --build` | Build the image from this repo before running. |

In PowerShell, without the wrapper:

```powershell
docker run --rm `
  -v "${PWD}:/workspace" `
  -v "${PWD}\sealed-secrets-cert.pem:/cert/sealed-secrets-cert.pem:ro" `
  ghcr.io/albertsen96/kubeseal-box my-app.secrets.yaml
```

Runnable versions of all the examples above live in [`examples/`](examples/), using a throwaway self-signed `example.p12` with the password `changeme`:

```bash
./seal.sh examples/from-p12.secrets.yaml
```

## Field reference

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

`data` produces `type: Opaque`; `fromP12` produces `type: kubernetes.io/tls` with `tls.crt` and `tls.key`. Keys must match Kubernetes' own rule for secret keys: `[-._a-zA-Z0-9]+`.

## Keep your inputs out of git

The manifest holds your credentials in plaintext — only the generated `*.sealed.yaml` belongs in the repo:

```gitignore
*.secrets.yaml
*.p12
*.pfx
```
