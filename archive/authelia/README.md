# Authelia archive

This directory holds the Authelia single sign-on proof of concept that ran at
`https://auth.dtlp.cc` before authentik replaced it. It is archived, not
deployed, and the live cluster no longer runs it.

The manifests are kept because the setup is a working example of OIDC plus
Traefik forward auth, and because the extras below are easy to forget. Restoring
it is not just `kubectl apply -k`.

The secret files are **placeholders**, not real values. Nothing in this
directory is Strongbox-encrypted.

## What is here

- `deployment.yaml`, `service.yaml`, `ingress.yaml`, `pvc.yaml`
- `resources/configuration.yml` — Authelia configuration, including the OIDC
  clients for ArgoCD, Grafana and Forgejo
- `placeholders/` — fake values for the session key, storage key, OIDC HMAC
  secret, reset-password JWT secret, JWKS, client secrets, users database and
  initial admin password
- `generate-secrets.sh` — writes real values into a new `secrets/` directory
- `network-policies.yaml` — default deny, DNS, same namespace, and ingress from
  Traefik on 9091
- `kustomization.yaml` — a `configMapGenerator` for `resources/configuration.yml`
  and a `secretGenerator` for `placeholders/`

The Deployment mounts `configuration.yml` from the generated ConfigMap and the
generated Secret at `/secrets`. The ConfigMap name is hashed, and the
Deployment's reference is rewritten by Kustomize.

`placeholders/users_database.yml` shows the user format with a fake Argon2id
hash. `placeholders/initial-password` is a fake password.

## What lives outside this directory

Authelia does not work from this directory alone. A restore needs all of the
following.

### Namespace and ArgoCD

- `kubernetes-manifests/kube-system/namespaces.yaml` creates the `auth`
  namespace.
- `kubernetes-manifests/argocd/argocd-project.yaml` lists `auth` under the
  `main` project's `sourceNamespaces` and `destinations`.
- `kubernetes-manifests/auth/argocd-app.yaml` is the Application. It now targets
  the same path for authentik, so a restore needs a separate Application or a
  temporary path switch.
- `scripts/bootstrap.sh` applies `kubernetes-manifests/auth`.
- The VoodooBox plugin reads the Strongbox keyring from the **destination**
  namespace. Copy the keyring Secret into `auth` before the app syncs:

  ```sh
  kubectl -n argocd get secret argocd-voodoobox-strongbox-keyring -o json |
    jq 'del(.metadata.namespace, .metadata.resourceVersion, .metadata.uid,
      .metadata.creationTimestamp, .metadata.managedFields,
      .metadata.selfLink, .metadata.annotations)' |
    kubectl -n auth apply -f -
  ```

  Without it the plugin cannot decrypt real secrets in `secrets/` and the app
  fails with `found ciphertext in Secret`.

### DNS

The IngressRoute uses the legacy annotation
`external-dns.alpha.kubernetes.io/target: private-ingress.dtlp.cc`. external-dns
v0.24 ignores that prefix unless the deployment has
`--enable-legacy-annotation-prefix`. Without it, `auth.dtlp.cc` never gets a
Cloudflare record. The flag is in
`kubernetes-manifests/kube-system/external-dns/deployment-patch.yaml`.

### Network policies

Traefik must be allowed to reach Authelia, and Grafana must be allowed to reach
Traefik:

- `kubernetes-manifests/ingress-controller/network-policies.yaml` has an egress
  rule to the `auth` namespace on **9091**.
- `kubernetes-manifests/monitoring/network-policies.yaml` has `allow-authelia`,
  which allows egress to the `ingress-controller` namespace and
  `192.168.0.50/32` on **443**.
- `archive/authelia/network-policies.yaml` allows ingress from
  `ingress-controller` on 9091.

The `192.168.0.50` entry is the MetalLB address. The namespace selector alone
was not enough under Calico, so both are present.

### Grafana

`kubernetes-manifests/monitoring/grafana/resources/grafana.ini` needs this
block:

```ini
[auth.generic_oauth]
enabled = true
name = Authelia
allow_sign_up = true
auto_login = false
scopes = openid profile email groups
auth_url = https://auth.dtlp.cc/api/oidc/authorization
token_url = https://auth.dtlp.cc/api/oidc/token
api_url = https://auth.dtlp.cc/api/oidc/userinfo
login_attribute_path = email
email_attribute_path = email
name_attribute_path = name
role_attribute_path = contains(groups[*], 'admins') && 'Admin' || 'Viewer'
```

`kubernetes-manifests/monitoring/grafana/grafana.yaml` sets:

- `GF_AUTH_GENERIC_OAUTH_CLIENT_ID=grafana`. The client ID must match the
  Authelia client, not the provider name.
- `GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET` from the `grafana` Secret, key
  `authelia-client-secret`. The same value was in the Authelia client secret.

The `grafana` Secret is generated from
`kubernetes-manifests/monitoring/grafana/secrets/grafana`, an env file. Add:

```text
authelia-client-secret=<value>
```

The matching Authelia client is in `resources/configuration.yml`:

```yaml
- client_id: 'grafana'
  client_name: 'Grafana'
  client_secret: '{{ secret "/secrets/oidc-grafana" }}'
  public: false
  authorization_policy: 'one_factor'
  consent_mode: 'implicit'
  redirect_uris:
    - 'https://grafana.dtlp.cc/login/generic_oauth'
  scopes: ['openid', 'profile', 'email', 'groups']
  userinfo_signed_response_alg: 'none'
  token_endpoint_auth_method: 'client_secret_basic'
```

The server-side token and userinfo calls must use `https://auth.dtlp.cc`.
Calling `http://authelia.auth.svc.cluster.local` fails with
`invalid X-Forwarded-Proto header value 'http'`: Authelia derives an HTTPS
issuer from the forwarded headers and the in-cluster URL is plain HTTP.

### Secrets

`placeholders/` holds fake values. Generate real ones with:

```sh
./generate-secrets.sh
```

The script writes a new `secrets/` directory and refuses to overwrite one. It
uses the Authelia image for the RSA keypair and the Argon2 hash, so Docker must
be available. Override the image or the first user:

```sh
USERNAME=dl EMAIL=dl@dtlp.cc ./generate-secrets.sh
```

It generates:

- `session_secret`, `storage_encryption_key`, `oidc_hmac_secret` and
  `reset_password_jwt_secret` — 64 hex characters from `openssl rand -hex 32`.
  `authelia crypto rand --length 64 --charset alphanumeric` is equivalent.
- `oidc_jwks.pem` — the RSA private key from
  `authelia crypto pair rsa generate`.
- `oidc-argocd`, `oidc-grafana` and `oidc-forgejo` — 64 hex characters.
- `initial-password` and a matching Argon2id hash in `users_database.yml`.

The same client secret must be in Authelia and the client application. For
Grafana, copy `secrets/oidc-grafana` into the `grafana` Secret as
`authelia-client-secret`.

To generate the values by hand:

```sh
for name in session_secret storage_encryption_key oidc_hmac_secret \
  reset_password_jwt_secret oidc-argocd oidc-grafana oidc-forgejo; do
  authelia crypto rand --length 64 --charset alphanumeric > "secrets/$name"
done

authelia crypto pair rsa generate --directory .
mv private.pem secrets/oidc_jwks.pem

authelia crypto hash generate argon2 --password "$PASSWORD"
```

Put the hash from the last command into `users_database.yml`:

```yaml
users:
  admin:
    displayname: Admin
    email: admin@dtlp.cc
    groups:
      - admins
    password: '<hash>'
```

The Deployment reads the first four through `AUTHELIA_*_FILE` environment
variables, and the OIDC HMAC and reset-password secrets through the template
filter in `configuration.yml`. Do not configure the same key through both
methods; Authelia refuses to start.

## Restore checklist

1. Stop authentik or use a different hostname; both cannot serve
   `auth.dtlp.cc`.
2. Copy this directory to `kubernetes-manifests/auth/authelia`.
3. Run `./generate-secrets.sh`, or rename `placeholders/` to `secrets/` and fill
   in the values by hand.
4. Restore `.gitattributes` and `.strongbox_recipient` from another namespace so
   Strongbox encrypts the real values, and point the `secretGenerator` at
   `secrets/`.
5. Add `authelia` to `kubernetes-manifests/auth/kustomization.yaml`.
6. Restore the namespace, project, bootstrap, DNS and network-policy entries
   above.
7. Copy the Strongbox keyring Secret into `auth`.
8. Apply `kubernetes-manifests/auth` and wait for the Deployment.
9. Restore the Grafana block and secret, then restart Grafana.
10. Verify `https://auth.dtlp.cc/api/health` and the OIDC discovery document.

## Known limitations

- The OIDC provider is labelled beta upstream.
- SQLite, one replica, no backup.
- No SMTP, so no self-service password reset.
- The users file is read-only; password changes are a commit and a restart.
- `one_factor` and `implicit` consent were used for the PoC. Use `two_factor`
  and explicit consent for anything real.
- Grafana maps the OIDC user to `admin@dtlp.cc`; the org role comes from the
  `groups` claim, but Grafana server admin is not granted.
