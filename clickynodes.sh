#!/usr/bin/env bash
# ClickyNodes Installer - safe interactive wrapper for the maintained Pterodactyl installer.
# Installs Panel + Wings on the SAME VPS. Does not overwrite an existing installation.
set -Eeuo pipefail
IFS=$'\n\t'

readonly PANEL_DOMAIN="panel.clicky.bond"
readonly NODE_DOMAIN="node.clicky.bond"
readonly UPSTREAM_INSTALLER="https://pterodactyl-installer.se"
readonly LOG_FILE="/var/log/clickynodes-installer.log"

BLUE='\033[1;94m'; CYAN='\033[0;96m'; WHITE='\033[1;97m'
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[0;33m'; RESET='\033[0m'

say(){ printf "${CYAN}%s${RESET}\n" "$*"; }
ok(){ printf "${GREEN}%s${RESET}\n" "$*"; }
warn(){ printf "${YELLOW}%s${RESET}\n" "$*"; }
die(){ printf "${RED}ERROR: %s${RESET}\n" "$*" >&2; exit 1; }
pause(){ read -r -p "Press Enter to return to menu..." _; }

banner(){
  clear 2>/dev/null || true
  printf "${BLUE}"
  cat <<'EOF'
   ______ _ _      _     _   _           _
  / _____| (_)    | |   | \ | |         | |
 | |     | |_  ___| | ___|  \| | ___   __| | ___  ___
 | |     | | |/ __| |/ _ \ . ` |/ _ \ / _` |/ _ \/ __|
 | |____ | | | (__| |  __/ |\  | (_) | (_| |  __/\__ \
  \_____|_|_|\___|_|\___|_| \_|\___/ \__,_|\___||___/
EOF
  printf "${RESET}\n"
  printf "${WHITE}       CLICKYNODES PANEL & NODE INSTALLER${RESET}\n"
  printf "${CYAN}       Panel: %s | Node: %s${RESET}\n\n" "$PANEL_DOMAIN" "$NODE_DOMAIN"
}

need_root(){
  [[ "${EUID}" -eq 0 ]] || die "Run as root: sudo -i, then run the installer."
}
check_os(){
  [[ -r /etc/os-release ]] || die "Cannot identify operating system."
  # shellcheck disable=SC1091
  . /etc/os-release
  [[ "${ID:-}" == "ubuntu" || "${ID:-}" == "debian" ]] || die "Use Ubuntu 22.04/24.04 or Debian 12/13."
  case "${ID}:${VERSION_ID}" in
    ubuntu:22.04|ubuntu:24.04|debian:12|debian:13) ;;
    *) die "Unsupported OS version: ${PRETTY_NAME:-unknown}. Use Ubuntu 22.04/24.04 or Debian 12/13." ;;
  esac
}
check_dns(){
  local ip
  ip="$(curl -4fsS --max-time 8 https://api.ipify.org 2>/dev/null || true)"
  [[ -n "$ip" ]] || { warn "Could not detect public IPv4 automatically."; return 0; }
  say "Detected public IPv4: $ip"
  say "Before SSL setup, create these DNS A records:"
  printf "  %-26s -> %s\n  %-26s -> %s\n" "$PANEL_DOMAIN" "$ip" "$NODE_DOMAIN" "$ip"
  warn "DNS must resolve to this VPS. If using Cloudflare, set both records to DNS-only during certificate issuance."
}
check_existing(){
  if [[ -d /var/www/pterodactyl || -f /etc/pterodactyl/config.yml || -f /etc/systemd/system/wings.service ]]; then
    warn "An existing Pterodactyl installation or Wings configuration was detected."
    warn "To protect existing servers and databases, this installer will NOT run a fresh install."
    warn "Use menu option 4 for status or option 5 for a backup. Upgrade separately after checking your current version."
    return 1
  fi
  return 0
}
run_upstream(){
  local choice="$1"
  check_os
  check_dns
  check_existing || return 1
  echo
  warn "The upstream installer is maintained by the Pterodactyl Installer community, not ClickyNodes."
  say "It will ask for panel domain, administrator details, SSL, and then install Wings."
  say "For the panel domain, enter: $PANEL_DOMAIN"
  say "Choose the option to install Panel + Wings on the same machine."
  read -r -p "Type INSTALL to continue on this VPS: " confirm
  [[ "$confirm" == "INSTALL" ]] || { warn "Cancelled."; return 0; }

  # Download and extract the user's custom panel ZIP into a separate directory.
  # This is source staging only; it is NOT installed over the Pterodactyl Panel.
  local bundle_url bundle_dir bundle_tmp
  bundle_url="https://github.com/xenith1234/Clicky-theme/raw/refs/heads/main/ClickyNodes-Panel-Full-Project.zip"
  bundle_dir="/opt/clickynodes-source"
  bundle_tmp="$(mktemp --suffix=.zip)"
  say "Downloading ClickyNodes project ZIP..."
  curl -fL --retry 3 --connect-timeout 15 "$bundle_url" -o "$bundle_tmp"
  command -v unzip >/dev/null 2>&1 || { apt-get update && apt-get install -y unzip; }
  unzip -tq "$bundle_tmp" >/dev/null || die "The GitHub ZIP failed archive validation."
  mkdir -p "$bundle_dir"
  # Extract into a versioned staging folder to avoid mixing old and new files.
  local extract_dir="$bundle_dir/source-$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$extract_dir"
  unzip -q "$bundle_tmp" -d "$extract_dir"
  rm -f "$bundle_tmp"
  ok "ZIP downloaded and extracted to: $extract_dir"
  warn "This ZIP is kept separate from /var/www/pterodactyl. It is not automatically installed as a Pterodactyl theme."

  say "Downloading installer for review..."
  local tmp
  tmp="$(mktemp)"
  trap 'rm -f "$tmp"' RETURN
  curl -fL --retry 3 --connect-timeout 15 "$UPSTREAM_INSTALLER" -o "$tmp"
  [[ -s "$tmp" ]] || die "Installer download was empty."
  bash -n "$tmp" || die "Downloaded upstream script failed Bash syntax validation."
  say "Starting upstream installer. Output is also logged to $LOG_FILE"
  touch "$LOG_FILE"; chmod 600 "$LOG_FILE"
  bash "$tmp" 2>&1 | tee -a "$LOG_FILE"
  ok "Upstream installer finished. Verify services before using the panel."
  post_install
}
post_install(){
  echo
  printf "${WHITE}NEXT: CONNECT THE NODE IN THE PANEL${RESET}\n"
  cat <<EOF
1. Open https://${PANEL_DOMAIN} and sign in with the administrator account.
2. Go to Admin -> Locations and create a location (example: ClickyNodes).
3. Go to Admin -> Nodes -> Create New.
4. Node name: ClickyNodes-01
   FQDN: ${NODE_DOMAIN}
   Scheme: HTTPS (if Wings SSL is enabled)
   Daemon port: 8080
   SFTP port: 2022
   Behind proxy: No, unless you deliberately proxy Wings.
5. Save the node, open its Configuration tab, and use Generate Token / Auto-Deploy.
6. Copy the generated command and run it on THIS SAME VPS as root.
7. Run: systemctl enable --now wings
8. Confirm the node shows as connected in the panel.

IMPORTANT:
- Both DNS records must point to this same VPS.
- Open TCP 80 and 443 for the web panel, TCP 8080 for Wings API,
  TCP 2022 for SFTP, and the game allocation ports you actually assign.
- Do not expose database or Redis ports publicly.
- If you use Cloudflare proxy, configure Wings SSL/reverse proxy correctly.
EOF
}
status(){
  echo
  for svc in nginx mariadb mysql redis-server php8.3-fpm wings docker; do
    if systemctl list-unit-files "${svc}.service" --no-legend 2>/dev/null | grep -q "${svc}.service"; then
      printf "%-18s " "$svc"
      systemctl is-active "$svc" 2>/dev/null || true
    fi
  done
  echo
  [[ -d /var/www/pterodactyl ]] && ok "Panel directory: present" || warn "Panel directory: not found"
  [[ -f /etc/pterodactyl/config.yml ]] && ok "Wings config: present" || warn "Wings config: not found"
  [[ -f "$LOG_FILE" ]] && say "Installer log: $LOG_FILE"
}
backup(){
  local stamp dest
  stamp="$(date +%Y%m%d-%H%M%S)"
  dest="/var/backups/clickynodes-$stamp"
  mkdir -p "$dest"
  chmod 700 "$dest"
  [[ -d /var/www/pterodactyl ]] && tar -czf "$dest/panel-files.tar.gz" -C /var/www pterodactyl
  [[ -d /etc/pterodactyl ]] && tar -czf "$dest/pterodactyl-config.tar.gz" -C /etc pterodactyl
  [[ -f /etc/nginx/sites-available/pterodactyl.conf ]] && cp -a /etc/nginx/sites-available/pterodactyl.conf "$dest/"
  [[ -f /etc/nginx/conf.d/pterodactyl.conf ]] && cp -a /etc/nginx/conf.d/pterodactyl.conf "$dest/"
  if command -v mariadb-dump >/dev/null 2>&1; then
    warn "Panel database backup is not automatic in this wrapper. Export it using credentials in /var/www/pterodactyl/.env and store it securely."
  fi
  ok "Configuration/files backup created: $dest"
  warn "This is not a complete disaster-recovery backup unless the panel database and server data volumes are also backed up."
}
menu(){
  while true; do
    banner
    cat <<'EOF'
  [1] Download/extract ClickyNodes ZIP, then install Panel + Wings on this SAME VPS
  [2] Install Panel only (fresh VPS only)
  [3] Install Wings only (existing panel already configured)
  [4] Check Panel / Wings / Docker status
  [5] Backup panel files and Wings configuration
  [6] Show installation log
  [7] Show node connection instructions
  [0] Exit

EOF
    read -r -p "Select an option: " choice
    case "$choice" in
      1) run_upstream both; pause ;;
      2) run_upstream panel; pause ;;
      3)
        check_os
        warn "Wings-only installation uses the upstream installer."
        read -r -p "Type INSTALL to continue: " confirm
        if [[ "$confirm" == "INSTALL" ]]; then
          tmp="$(mktemp)"
          curl -fL --retry 3 "$UPSTREAM_INSTALLER" -o "$tmp"
          bash -n "$tmp" && bash "$tmp" 2>&1 | tee -a "$LOG_FILE"
          rm -f "$tmp"
        fi
        pause ;;
      4) status; pause ;;
      5) backup; pause ;;
      6) [[ -f "$LOG_FILE" ]] && tail -n 100 "$LOG_FILE" || warn "No installer log yet."; pause ;;
      7) post_install; pause ;;
      0) exit 0 ;;
      *) warn "Invalid option."; sleep 1 ;;
    esac
  done
}
need_root
menu
