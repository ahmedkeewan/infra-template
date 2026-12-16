# shellcheck shell=bash
# Shared by the backup scripts. Secrets are read literally, never sourced.
secrets=/srv/app/secrets
val() { sed -n "s/^$2=//p" "$secrets/$1" | head -n1; }
# Signed S3 request to the vault. The key goes through stdin so `ps` can't see it.
vault() { # path-or-query, extra curl args...
  local path=$1; shift
  printf 'user = "%s:%s"\n' "$(val backup.env VAULT_KEY)" "$(val backup.env VAULT_KEY_SECRET)" |
    curl -fsS -K - --aws-sigv4 aws:amz:auto:s3 -H 'x-amz-content-sha256: UNSIGNED-PAYLOAD' \
      "$@" "$(val backup.env VAULT_URL)$path"
}
ping_hc() { curl -fsS -m 10 --retry 3 "$1" >/dev/null || true; }
VAULT_PASS=$(val backup.env VAULT_PASS); export VAULT_PASS
crypt() { openssl enc -aes-256-cbc -pbkdf2 -pass env:VAULT_PASS "$@"; }
