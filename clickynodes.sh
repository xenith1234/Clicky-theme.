#!/usr/bin/env bash
set -Eeuo pipefail
[[ $EUID -eq 0 ]] || { echo 'Run as root: sudo -i'; exit 1; }
DOMAIN="${1:-panel.clicky.bond}"
REPO_ZIP_URL="${CLICKYNODES_ZIP_URL:-https://github.com/xenith1234/Clicky-theme./raw/refs/heads/main/ClickyNodes-Panel-Full-Project.zip}"
APP_DIR=/opt/clickynodes-panel
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y ca-certificates curl unzip nginx certbot python3-certbot-nginx openssl
if ! command -v docker >/dev/null 2>&1; then
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  . /etc/os-release
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${VERSION_CODENAME} stable" >/etc/apt/sources.list.d/docker.list
  apt-get update
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
fi
mkdir -p "$APP_DIR"
TMP=$(mktemp --suffix=.zip); trap 'rm -f "$TMP"' EXIT
curl -fL --retry 3 --connect-timeout 20 "$REPO_ZIP_URL" -o "$TMP"
unzip -tq "$TMP"
STAGE=$(mktemp -d); unzip -q "$TMP" -d "$STAGE"
# Accept either a root project ZIP or a GitHub source archive with one top-level directory.
if [[ -f "$STAGE/docker-compose.yml" ]]; then SRC="$STAGE"; else SRC=$(find "$STAGE" -mindepth 2 -maxdepth 2 -name docker-compose.yml -printf '%h\n' | head -1); fi
[[ -n "${SRC:-}" && -f "$SRC/docker-compose.yml" ]] || { echo 'ZIP does not contain docker-compose.yml at its project root.'; exit 1; }
# Preserve existing .env and database volume; never erase the app directory.
if [[ -f "$APP_DIR/.env" ]]; then cp -a "$APP_DIR/.env" "$APP_DIR/.env.backup.$(date +%s)"; fi
cp -a "$SRC/." "$APP_DIR/"
cd "$APP_DIR"
if [[ ! -f .env ]]; then
  cp .env.example .env
  DBPASS=$(openssl rand -hex 24); JWT=$(openssl rand -hex 48); ADMINPASS=$(openssl rand -hex 18)
  sed -i "s/REPLACE_WITH_LONG_RANDOM_PASSWORD/$DBPASS/;s/REPLACE_WITH_AT_LEAST_64_RANDOM_CHARACTERS/$JWT/;s/REPLACE_WITH_LONG_RANDOM_ADMIN_PASSWORD/$ADMINPASS/" .env
  echo "BOOTSTRAP_ADMIN_EMAIL=admin@${DOMAIN}" >> .env
  echo "Generated initial admin password: $ADMINPASS"
  echo 'SAVE THIS PASSWORD NOW. It will not be shown again.'
fi
chmod 600 .env
# Build app stack; bind only through internal Docker network.
docker compose up -d --build
cat >/etc/nginx/sites-available/clickynodes-panel <<EOF
server {
 listen 80;
 server_name ${DOMAIN};
 location / { proxy_pass http://127.0.0.1:3000; proxy_http_version 1.1; proxy_set_header Host \$host; proxy_set_header X-Real-IP \$remote_addr; proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for; proxy_set_header X-Forwarded-Proto \$scheme; proxy_set_header Upgrade \$http_upgrade; proxy_set_header Connection "upgrade"; }
}
EOF
# Frontend port exposure through compose is required for host Nginx.
# Add loopback mapping to the frontend service if absent.
if ! grep -q '127.0.0.1:3000:3000' docker-compose.yml; then
  sed -i '/    expose: \["3000"\]/a\    ports: ["127.0.0.1:3000:3000"]' docker-compose.yml
  docker compose up -d --build
fi
ln -sf /etc/nginx/sites-available/clickynodes-panel /etc/nginx/sites-enabled/clickynodes-panel
nginx -t && systemctl reload nginx
IP=$(curl -4fsS https://api.ipify.org || true)
echo "Panel app deployed to $APP_DIR"
echo "Create DNS A record: ${DOMAIN} -> ${IP:-YOUR_VPS_IP}"
echo "After DNS resolves, run: certbot --nginx -d ${DOMAIN}"
echo "Then open https://${DOMAIN}/register"
echo 'This deploys the custom dashboard/account foundation only; it does not install Pterodactyl or Wings.'
