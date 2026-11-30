# Sealed Secrets

Sealed Secrets allows you to encrypt Kubernetes secrets so they can be
safely stored in Git repositories, even public ones.

## How It Works

- Controller runs in your cluster with a private encryption key
- You use `kubeseal` CLI with the public key to encrypt secrets
- Encrypted SealedSecret goes to Git (safe to be public!)
- Controller decrypts it in the cluster and creates a regular Secret

## Security Model

- Public key encryption (like HTTPS certificates)
- Only the controller can decrypt sealed secrets
- Without the private key, encrypted secrets are useless
- Safe to commit encrypted secrets to public repos

## Installing kubeseal CLI

### macOS

```bash
brew install kubeseal
```

### Linux

```bash
wget https://github.com/bitnami-labs/sealed-secrets/releases/download/v0.27.4/kubeseal-0.27.4-linux-amd64.tar.gz
tar -xvzf kubeseal-0.27.4-linux-amd64.tar.gz kubeseal
sudo install -m 755 kubeseal /usr/local/bin/kubeseal
```

## Creating a SealedSecret

### Method 1: From existing secret

```bash
# Get the public key (save for later use)
kubeseal --fetch-cert --controller-namespace=kube-system \
  > pub-sealed-secrets.pem

# Seal an existing secret
kubectl get secret my-secret -n my-namespace -o yaml | \
  kubeseal --format=yaml \
    --cert=pub-sealed-secrets.pem \
    --controller-namespace=kube-system > sealed-my-secret.yaml

# Commit to Git
git add sealed-my-secret.yaml
git commit -m "Add sealed secret"
```

### Method 2: From scratch

```bash
# Create a secret locally (DON'T commit this!)
kubectl create secret generic my-secret \
  --from-literal=password=supersecret \
  --dry-run=client -o yaml > temp-secret.yaml

# Seal it
kubeseal --format=yaml \
  --cert=pub-sealed-secrets.pem < temp-secret.yaml > sealed-secret.yaml

# Clean up the plaintext version
rm temp-secret.yaml

# Commit the sealed version
git add sealed-secret.yaml
```

## Disaster Recovery

**CRITICAL**: If you lose the sealing key and your cluster is destroyed,
you cannot decrypt your sealed secrets!

### Backup the Sealing Keys

The backup is a 1Password document in the "Mosher Home" vault named
"sealed-secrets keys". It holds every key, not just the newest one: a
SealedSecret can only be decrypted by the key that sealed it, and the
controller keeps all of them.

Key renewal is off (`keyrenewperiod: "0"` in `application.yaml`), so the
set only changes when someone rotates on purpose. Back up again after that.

`op` on battlestation needs the desktop app, so run this from the Mac. It
refuses to save an empty or short export:

```bash
k=$(ssh battlestation-ubuntu.local 'KUBECONFIG=$HOME/k3s.yaml kubectl -n kube-system get secret -l sealedsecrets.bitnami.com/sealed-secrets-key -o yaml') && [ ${#k} -gt 10000 ] && print -r -- "$k" | op document create - --vault "Mosher Home" --title "sealed-secrets keys" --file-name "sealed-secrets-keys-$(date +%F).yaml"
```

Check it: `op document get "sealed-secrets keys" --vault "Mosher Home" | grep -c 'tls.key:'`
should print the key count (`kubectl -n kube-system get secret -l
sealedsecrets.bitnami.com/sealed-secrets-key --no-headers | wc -l`).

### Restore After Cluster Rebuild

Restore the keys before the controller starts, or right after, then restart
it so it loads them:

```bash
op document get "sealed-secrets keys" --vault "Mosher Home" | kubectl apply -f -
kubectl -n kube-system rollout restart deploy/sealed-secrets-controller
```

If the controller made a fresh key before the restore, that key is harmless.
It becomes the one new secrets are sealed with, so back up again.

### Rotating the key

Rotation only helps if every SealedSecret is resealed with the new key and
the old keys are then deleted. To do it, add `keycutofftime` (an RFC 1123
date, `date -R`) to the Helm values, reseal every SealedSecret, delete the
old key Secrets, and back up again.

## Using in Apps

In your app's directory, create a SealedSecret:

```yaml
apiVersion: bitnami.com/v1alpha1
kind: SealedSecret
metadata:
  name: my-app-secrets
  namespace: my-app
spec:
  encryptedData:
    password: AgB8... # Encrypted with kubeseal
  template:
    metadata:
      name: my-app-secrets
```

The controller will automatically create a Secret from this:

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: my-app-secrets
  namespace: my-app
data:
  password: c3VwZXJzZWNyZXQ=  # base64 encoded, decrypted by controller
```

## Best Practices

- Backup the sealing key immediately after installation
- Never commit unsealed secrets to Git
- Use different namespaces for different apps (scope-based encryption)
- Rotate secrets periodically
- Test your backup restoration process

## Troubleshooting

### SealedSecret not decrypting

```bash
# Check controller logs
kubectl logs -n kube-system -l app.kubernetes.io/name=sealed-secrets

# Check the SealedSecret status
kubectl describe sealedsecret my-secret -n my-namespace
```

### Re-seal after key rotation

```bash
# Fetch the new public cert
kubeseal --fetch-cert --controller-namespace=kube-system \
  > pub-sealed-secrets-new.pem

# Re-seal your secrets with the new cert
```
