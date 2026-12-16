#!/usr/bin/env bash
# Sets up or re-syncs a server (Ubuntu). Safe to re-run.
#   sudo ./provision/bootstrap.sh prod|staging
set -euo pipefail
role=${1:?usage: bootstrap.sh prod|staging}
[[ $role == prod || $role == staging ]] || { echo "role must be prod or staging" >&2; exit 1; }
here=$(cd "$(dirname "$0")/.." && pwd)
shopt -s nullglob
keys=("$here"/provision/users/*.pub)
(( ${#keys[@]} )) || { echo "add provision/users/<you>.pub first, or you lock yourself out" >&2; exit 1; }

# Docker and cloudflared from their own repos.
apt-get update -q
apt-get install -y -q ca-certificates curl ufw unattended-upgrades jq openssl
install -d -m 755 /etc/apt/keyrings
repo() { # key file (.gpg = binary, .asc = armored), key url, "deb line"
  [ -e "/etc/apt/keyrings/$1" ] || curl -fsSL "$2" -o "/etc/apt/keyrings/$1"
  echo "deb [signed-by=/etc/apt/keyrings/$1] $3" > "/etc/apt/sources.list.d/${1%.*}.list"
}
. /etc/os-release
repo docker.asc https://download.docker.com/linux/ubuntu/gpg "https://download.docker.com/linux/ubuntu $VERSION_CODENAME stable"
repo cloudflared.gpg https://pkg.cloudflare.com/cloudflare-main.gpg "https://pkg.cloudflare.com/cloudflared any main"
apt-get update -q
# --no-upgrade: upgrading Docker restarts every container; do it on purpose.
apt-get install -y -q --no-upgrade docker-ce docker-ce-cli containerd.io docker-compose-plugin docker-buildx-plugin cloudflared

[ -e /etc/docker/daemon.json ] || {
  echo '{"log-driver":"json-file","log-opts":{"max-size":"50m","max-file":"5"},"live-restore":true}' > /etc/docker/daemon.json
  systemctl restart docker
}

install -d -m 755 /srv/app /srv/app/data /srv/app/data/postgres /srv/app/data/qdrant /srv/app/data/alloy /srv/app/config
install -d -m 700 /srv/app/secrets /srv/app/backup
chown 999:999 /srv/app/data/postgres
echo "$role" > /srv/app/role

# People: one user per provision/users/<name>.pub. A "# expires: YYYY-MM-DD" line
# ends access on that date. Every one of them is root-equivalent.
getent group infra >/dev/null || groupadd infra
echo '%infra ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/infra
chmod 440 /etc/sudoers.d/infra
for f in "${keys[@]}"; do
  u=$(basename "$f" .pub)
  id "$u" &>/dev/null || adduser --disabled-password --gecos "" "$u"
  usermod -aG infra,docker -e "$(sed -n 's/^# expires: *//p' "$f")" "$u"
  install -d -m 700 -o "$u" -g "$u" "/home/$u/.ssh"
  grep -v '^#' "$f" | install -m 600 -o "$u" -g "$u" /dev/stdin "/home/$u/.ssh/authorized_keys"
done
# Anyone whose file is gone: lock, drop keys and groups, end their sessions.
for u in $(getent group infra | cut -d: -f4 | tr , ' '); do
  [ -e "$here/provision/users/$u.pub" ] && continue
  usermod -L -e 1 -G "" "$u"
  rm -f "/home/$u/.ssh/authorized_keys"
  pkill -KILL -u "$u" || true
  echo "removed $u"
done

# CI's key can run the deploy script and nothing else.
install -m 755 "$here/provision/deploy.sh" /usr/local/sbin/app-deploy
id deploy &>/dev/null || adduser --disabled-password --gecos "" deploy
echo 'deploy ALL=(root) NOPASSWD: /usr/local/sbin/app-deploy ""' > /etc/sudoers.d/app-deploy
chmod 440 /etc/sudoers.d/app-deploy
if [ -e "$here/provision/deploy.pub" ]; then
  install -d -m 700 -o deploy -g deploy /home/deploy/.ssh
  sed 's|^|restrict,command="sudo /usr/local/sbin/app-deploy" |' "$here/provision/deploy.pub" |
    install -m 600 -o deploy -g deploy /dev/stdin /home/deploy/.ssh/authorized_keys
fi

printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin no\n' > /etc/ssh/sshd_config.d/10-app.conf
sshd -t
systemctl try-reload-or-restart ssh

# Tunnel: token from `tofu output -raw tunnel_token`, saved to /etc/cloudflared/token.
if [ -s /etc/cloudflared/token ]; then
  chmod 600 /etc/cloudflared/token
  cat > /etc/systemd/system/cloudflared.service <<'UNIT'
[Unit]
Description=Cloudflare Tunnel
After=network-online.target
Wants=network-online.target
[Service]
ExecStart=/usr/bin/cloudflared tunnel --no-autoupdate run --token-file /etc/cloudflared/token
Restart=always
RestartSec=5
[Install]
WantedBy=multi-user.target
UNIT
  systemctl daemon-reload && systemctl enable --now cloudflared
fi

# Close every public port once SSH through the tunnel works:
#   sudo touch /srv/app/tunnel-only && sudo ./provision/bootstrap.sh <role>
# The tunnel reaches sshd and the api over localhost, which ufw always allows.
if [ -e /srv/app/tunnel-only ]; then
  ufw default deny incoming && ufw --force enable
fi

{
  echo '# Managed by bootstrap.sh'
  if [ "$role" = prod ]; then
    echo "30 3 * * * root bash /srv/app/infra/backup/nightly.sh 2>&1 | logger -t app-backup"
  else
    echo "0 6 * * 0 root bash /srv/app/infra/backup/restore-test.sh 2>&1 | logger -t app-restore"
  fi
} > /etc/cron.d/app
echo "bootstrap ok ($role)"
