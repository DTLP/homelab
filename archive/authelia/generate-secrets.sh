#!/usr/bin/env bash
#
# Generate the Authelia secrets for a restored archive.
#
# Usage:
#   ./generate-secrets.sh [secrets-dir]
#
# Environment:
#   AUTHELIA_IMAGE  Image used for the RSA keypair and Argon2 hash.
#   USERNAME        First user to create in users_database.yml.
#   EMAIL           Email for that user.
#
set -euo pipefail

AUTHELIA_IMAGE=${AUTHELIA_IMAGE:-docker.io/authelia/authelia:4.39.28}
USERNAME=${USERNAME:-admin}
EMAIL=${EMAIL:-admin@dtlp.cc}
SECRETS_DIR=${1:-secrets}

if [[ -e "$SECRETS_DIR" ]]; then
  echo "refusing to overwrite $SECRETS_DIR; remove it or choose another path" >&2
  exit 1
fi

umask 077
mkdir -p "$SECRETS_DIR"

for name in \
  session_secret \
  storage_encryption_key \
  oidc_hmac_secret \
  reset_password_jwt_secret \
  oidc-argocd \
  oidc-grafana \
  oidc-forgejo; do
  openssl rand -hex 32 > "$SECRETS_DIR/$name"
done

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT

docker run --rm -u "$(id -u):$(id -g)" -v "$tmpdir":/keys \
  --entrypoint authelia "$AUTHELIA_IMAGE" \
  crypto pair rsa generate --directory /keys >/dev/null
mv "$tmpdir/private.pem" "$SECRETS_DIR/oidc_jwks.pem"

openssl rand -hex 16 > "$SECRETS_DIR/initial-password"
password=$(<"$SECRETS_DIR/initial-password")
hash=$(docker run --rm --entrypoint authelia "$AUTHELIA_IMAGE" \
  crypto hash generate argon2 --password "$password" |
  sed -n 's/^Digest: //p')
if [[ -z "$hash" ]]; then
  echo "failed to generate the Argon2 hash" >&2
  exit 1
fi

cat > "$SECRETS_DIR/users_database.yml" <<EOF
users:
  $USERNAME:
    displayname: $USERNAME
    email: $EMAIL
    groups:
      - admins
    password: '$hash'
EOF

echo "secrets written to $SECRETS_DIR"
echo "the initial password is in $SECRETS_DIR/initial-password"
