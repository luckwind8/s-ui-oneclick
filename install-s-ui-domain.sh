#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_VERSION="0.1.0"
SUI_REPO="alireza0/s-ui"
SUI_BIN="/usr/local/s-ui/sui"
SUI_DB="/usr/local/s-ui/db/s-ui.db"
CERT_ROOT="/root/cert"
DEFAULT_PANEL_PORT="443"
DEFAULT_PANEL_PATH="/app/"
DEFAULT_SUB_PORT="2096"
DEFAULT_SUB_PATH="/sub/"
FRESH_INSTALL=0
GENERATED_USERNAME=""
GENERATED_PASSWORD=""

red='\033[0;31m'
green='\033[0;32m'
yellow='\033[0;33m'
plain='\033[0m'

log() { echo -e "${green}[INFO]${plain} $*"; }
warn() { echo -e "${yellow}[WARN]${plain} $*"; }
die() { echo -e "${red}[ERROR]${plain} $*" >&2; exit 1; }

usage() {
  cat <<EOF
s-ui one-click domain installer v${SCRIPT_VERSION}

Usage:
  bash install-s-ui-domain.sh --domain panel.example.com [options]

Options:
  --domain DOMAIN           Required. Domain that points to this server.
  --email EMAIL             Optional ACME account email. If omitted, acme.sh uses no-email mode.
  --panel-port PORT         Panel HTTPS port. Default: ${DEFAULT_PANEL_PORT}
  --panel-path PATH         Panel path. Default: ${DEFAULT_PANEL_PATH}
  --sub-port PORT           Subscription port. Default: ${DEFAULT_SUB_PORT}
  --sub-path PATH           Subscription path. Default: ${DEFAULT_SUB_PATH}
  --username USER           Admin username. Default: generated on fresh install.
  --password PASS           Admin password. Default: generated on fresh install.
  --version VERSION         Install a specific s-ui release tag instead of latest.
  --skip-dns-check          Skip domain A/AAAA record verification.
  --skip-cert               Do not issue a certificate; install/configure HTTP only.
  --force-cert              Force reissue the certificate.
  --no-sub-tls              Do not attach the same certificate/domain to subscription settings.
  --help                    Show this help.

Examples:
  bash install-s-ui-domain.sh --domain panel.example.com --email admin@example.com
  bash install-s-ui-domain.sh --domain panel.example.com --panel-port 8443 --username admin --password 'change-me'
EOF
}

DOMAIN=""
EMAIL=""
PANEL_PORT="${DEFAULT_PANEL_PORT}"
PANEL_PATH="${DEFAULT_PANEL_PATH}"
SUB_PORT="${DEFAULT_SUB_PORT}"
SUB_PATH="${DEFAULT_SUB_PATH}"
USERNAME=""
PASSWORD=""
SUI_VERSION=""
SKIP_DNS_CHECK=0
SKIP_CERT=0
FORCE_CERT=0
SET_SUB_TLS=1

while [[ $# -gt 0 ]]; do
  case "$1" in
    --domain) DOMAIN="${2:-}"; shift 2 ;;
    --email) EMAIL="${2:-}"; shift 2 ;;
    --panel-port) PANEL_PORT="${2:-}"; shift 2 ;;
    --panel-path) PANEL_PATH="${2:-}"; shift 2 ;;
    --sub-port) SUB_PORT="${2:-}"; shift 2 ;;
    --sub-path) SUB_PATH="${2:-}"; shift 2 ;;
    --username) USERNAME="${2:-}"; shift 2 ;;
    --password) PASSWORD="${2:-}"; shift 2 ;;
    --version) SUI_VERSION="${2:-}"; shift 2 ;;
    --skip-dns-check) SKIP_DNS_CHECK=1; shift ;;
    --skip-cert) SKIP_CERT=1; shift ;;
    --force-cert) FORCE_CERT=1; shift ;;
    --no-sub-tls) SET_SUB_TLS=0; shift ;;
    --help|-h) usage; exit 0 ;;
    *) die "Unknown option: $1" ;;
  esac
done

[[ $EUID -eq 0 ]] || die "Please run as root: sudo -i"
[[ -n "$DOMAIN" ]] || { usage; die "--domain is required"; }
[[ "$PANEL_PORT" =~ ^[0-9]+$ ]] && (( PANEL_PORT >= 1 && PANEL_PORT <= 65535 )) || die "Invalid --panel-port"
[[ "$SUB_PORT" =~ ^[0-9]+$ ]] && (( SUB_PORT >= 1 && SUB_PORT <= 65535 )) || die "Invalid --sub-port"
[[ "$PANEL_PATH" == /* ]] || PANEL_PATH="/${PANEL_PATH}"
[[ "$PANEL_PATH" == */ ]] || PANEL_PATH="${PANEL_PATH}/"
[[ "$SUB_PATH" == /* ]] || SUB_PATH="/${SUB_PATH}"
[[ "$SUB_PATH" == */ ]] || SUB_PATH="${SUB_PATH}/"

if [[ -f /etc/os-release ]]; then
  # shellcheck disable=SC1091
  source /etc/os-release
  RELEASE="${ID}"
else
  die "Cannot detect Linux distribution"
fi

pkg_install() {
  case "${RELEASE}" in
    centos|almalinux|rocky|oracle)
      yum -y install "$@"
      ;;
    fedora)
      dnf -y install "$@"
      ;;
    arch|manjaro|parch)
      pacman -Sy --noconfirm "$@"
      ;;
    opensuse-tumbleweed|opensuse-leap)
      zypper --non-interactive install "$@"
      ;;
    *)
      apt-get update
      DEBIAN_FRONTEND=noninteractive apt-get install -y -q "$@"
      ;;
  esac
}

arch() {
  case "$(uname -m)" in
    x86_64|x64|amd64) echo "amd64" ;;
    i*86|x86) echo "386" ;;
    armv8*|armv8|arm64|aarch64) echo "arm64" ;;
    armv7*|armv7|arm) echo "armv7" ;;
    armv6*|armv6) echo "armv6" ;;
    armv5*|armv5) echo "armv5" ;;
    s390x) echo "s390x" ;;
    *) die "Unsupported CPU architecture: $(uname -m)" ;;
  esac
}

ensure_tools() {
  local missing=()
  for cmd in curl wget tar openssl sqlite3 awk sed grep; do
    command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
  done
  command -v socat >/dev/null 2>&1 || missing+=(socat)
  if ((${#missing[@]} == 0)); then
    return
  fi

  log "Installing required packages: ${missing[*]}"
  case "${RELEASE}" in
    centos|almalinux|rocky|oracle|fedora)
      pkg_install curl wget tar openssl sqlite ca-certificates socat
      ;;
    *)
      pkg_install curl wget tar openssl sqlite3 ca-certificates socat
      ;;
  esac
}

random_token() {
  openssl rand -base64 18 | tr -d '\n' | tr '/+' '_-' | cut -c1-20
}

public_ips() {
  {
    curl -4fsS --max-time 5 https://api.ipify.org || true
    echo
    curl -6fsS --max-time 5 https://api64.ipify.org || true
    echo
  } | awk 'NF && !seen[$0]++'
}

domain_ips() {
  {
    getent ahosts "$DOMAIN" 2>/dev/null | awk '{print $1}' || true
    if command -v dig >/dev/null 2>&1; then
      dig +short A "$DOMAIN" || true
      dig +short AAAA "$DOMAIN" || true
    fi
  } | awk 'NF && !seen[$0]++'
}

check_dns() {
  [[ "$SKIP_DNS_CHECK" -eq 1 ]] && { warn "Skipping DNS verification"; return; }

  log "Checking DNS for ${DOMAIN}"
  mapfile -t server_ips < <(public_ips)
  mapfile -t resolved_ips < <(domain_ips)

  ((${#server_ips[@]} > 0)) || die "Could not detect this server public IP. Use --skip-dns-check if you are sure."
  ((${#resolved_ips[@]} > 0)) || die "${DOMAIN} has no A/AAAA records yet."

  local match=0
  for server_ip in "${server_ips[@]}"; do
    for resolved_ip in "${resolved_ips[@]}"; do
      [[ "$server_ip" == "$resolved_ip" ]] && match=1
    done
  done

  if [[ "$match" -ne 1 ]]; then
    printf '%s\n' "Server IP(s): ${server_ips[*]}" "Domain IP(s): ${resolved_ips[*]}"
    die "DNS does not point to this server. Update DNS or rerun with --skip-dns-check."
  fi
}

stop_port80_services() {
  PORT80_SERVICES=()
  SUI_WAS_ACTIVE=0
  if systemctl is-active --quiet s-ui; then
    SUI_WAS_ACTIVE=1
    log "Stopping s-ui temporarily for ACME HTTP validation"
    systemctl stop s-ui
  fi
  for svc in nginx apache2 httpd caddy; do
    if systemctl is-active --quiet "$svc"; then
      PORT80_SERVICES+=("$svc")
      log "Stopping ${svc} temporarily for ACME HTTP validation"
      systemctl stop "$svc"
    fi
  done
}

restore_port80_services() {
  if [[ "${SUI_WAS_ACTIVE:-0}" -eq 1 ]]; then
    log "Starting s-ui again"
    systemctl start s-ui || warn "Could not restart s-ui; check it manually"
  fi
  for svc in "${PORT80_SERVICES[@]:-}"; do
    log "Starting ${svc} again"
    systemctl start "$svc" || warn "Could not restart ${svc}; check it manually"
  done
}

ensure_acme() {
  if [[ ! -x "$HOME/.acme.sh/acme.sh" ]]; then
    log "Installing acme.sh"
    if [[ -n "$EMAIL" ]]; then
      curl -fsSL https://get.acme.sh | sh -s email="$EMAIL"
    else
      curl -fsSL https://get.acme.sh | sh
    fi
  fi
  "$HOME/.acme.sh/acme.sh" --set-default-ca --server letsencrypt
}

issue_cert() {
  [[ "$SKIP_CERT" -eq 1 ]] && return

  ensure_acme
  mkdir -p "${CERT_ROOT}/${DOMAIN}"
  stop_port80_services

  local issue_args=(--issue -d "$DOMAIN" --standalone --httpport 80)
  [[ "$FORCE_CERT" -eq 1 ]] && issue_args+=(--force)
  if [[ -n "$EMAIL" ]]; then
    issue_args+=(--accountemail "$EMAIL")
  fi

  log "Issuing Let's Encrypt certificate for ${DOMAIN}"
  if ! "$HOME/.acme.sh/acme.sh" "${issue_args[@]}"; then
    restore_port80_services
    die "Certificate issuance failed. Check DNS, port 80, and acme.sh logs."
  fi

  log "Installing certificate to ${CERT_ROOT}/${DOMAIN}"
  if ! "$HOME/.acme.sh/acme.sh" --install-cert -d "$DOMAIN" \
    --key-file "${CERT_ROOT}/${DOMAIN}/privkey.pem" \
    --fullchain-file "${CERT_ROOT}/${DOMAIN}/fullchain.pem" \
    --reloadcmd "systemctl restart s-ui"; then
    restore_port80_services
    die "Certificate installation failed."
  fi

  chmod 600 "${CERT_ROOT}/${DOMAIN}/privkey.pem"
  chmod 644 "${CERT_ROOT}/${DOMAIN}/fullchain.pem"
  "$HOME/.acme.sh/acme.sh" --upgrade --auto-upgrade
  restore_port80_services
}

install_sui() {
  local tmp_dir="/tmp/s-ui-oneclick.$$"
  local sui_arch
  local release_tag
  local archive

  [[ -f "$SUI_DB" ]] || FRESH_INSTALL=1
  sui_arch="$(arch)"
  mkdir -p "$tmp_dir"

  if [[ -n "$SUI_VERSION" ]]; then
    release_tag="$SUI_VERSION"
  else
    release_tag="$(curl -fsSL "https://api.github.com/repos/${SUI_REPO}/releases/latest" | sed -nE 's/.*"tag_name"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p' | head -n1 || true)"
  fi
  [[ -n "$release_tag" ]] || die "Could not determine latest s-ui release"

  archive="${tmp_dir}/s-ui-linux-${sui_arch}.tar.gz"
  log "Downloading s-ui ${release_tag} for linux-${sui_arch}"
  curl -fL "https://github.com/${SUI_REPO}/releases/download/${release_tag}/s-ui-linux-${sui_arch}.tar.gz" -o "$archive"

  if [[ -e /usr/local/s-ui ]]; then
    systemctl stop s-ui 2>/dev/null || true
  fi

  tar -xzf "$archive" -C "$tmp_dir"
  chmod +x "${tmp_dir}/s-ui/sui" "${tmp_dir}/s-ui/s-ui.sh"
  cp "${tmp_dir}/s-ui/s-ui.sh" /usr/bin/s-ui
  cp -rf "${tmp_dir}/s-ui" /usr/local/
  cp -f "${tmp_dir}/s-ui/"*.service /etc/systemd/system/
  rm -rf "$tmp_dir"

  [[ -x "$SUI_BIN" ]] || die "s-ui binary not found after install: ${SUI_BIN}"
}

backup_db() {
  [[ -f "$SUI_DB" ]] || return
  local backup="${SUI_DB}.before-oneclick.$(date +%Y%m%d-%H%M%S)"
  cp -a "$SUI_DB" "$backup"
  log "Database backup: ${backup}"
}

sqlite_set() {
  local key="$1"
  local value="$2"
  sqlite3 "$SUI_DB" \
    "UPDATE settings SET value='${value}' WHERE key='${key}';
     INSERT INTO settings(key,value)
     SELECT '${key}', '${value}'
     WHERE changes() = 0;"
}

sql_escape() {
  printf "%s" "$1" | sed "s/'/''/g"
}

format_url() {
  local proto="$1"
  local domain="$2"
  local port="$3"
  local path="$4"
  local port_part=":${port}"

  if [[ "$proto" == "https" && "$port" == "443" ]]; then
    port_part=""
  elif [[ "$proto" == "http" && "$port" == "80" ]]; then
    port_part=""
  fi

  printf "%s://%s%s%s" "$proto" "$domain" "$port_part" "$path"
}

configure_sui() {
  log "Migrating s-ui database"
  "$SUI_BIN" migrate
  [[ -f "$SUI_DB" ]] || die "Database not found: ${SUI_DB}"

  backup_db

  log "Setting panel/subscription ports and paths"
  "$SUI_BIN" setting -port "$PANEL_PORT" -path "$PANEL_PATH" -subPort "$SUB_PORT" -subPath "$SUB_PATH"

  local cert_file=""
  local key_file=""
  if [[ "$SKIP_CERT" -ne 1 ]]; then
    cert_file="${CERT_ROOT}/${DOMAIN}/fullchain.pem"
    key_file="${CERT_ROOT}/${DOMAIN}/privkey.pem"
    [[ -f "$cert_file" && -f "$key_file" ]] || die "Certificate files are missing"
  fi

  log "Writing domain and certificate settings"
  sqlite_set "webDomain" "$(sql_escape "$DOMAIN")"
  sqlite_set "webCertFile" "$(sql_escape "$cert_file")"
  sqlite_set "webKeyFile" "$(sql_escape "$key_file")"

  if [[ "$SET_SUB_TLS" -eq 1 ]]; then
    sqlite_set "subDomain" "$(sql_escape "$DOMAIN")"
    sqlite_set "subCertFile" "$(sql_escape "$cert_file")"
    sqlite_set "subKeyFile" "$(sql_escape "$key_file")"
  fi

  if [[ -z "$USERNAME" && -z "$PASSWORD" && "$FRESH_INSTALL" -eq 1 ]]; then
    GENERATED_USERNAME="admin_$(random_token | cut -c1-8)"
    GENERATED_PASSWORD="$(random_token)"
    USERNAME="$GENERATED_USERNAME"
    PASSWORD="$GENERATED_PASSWORD"
  fi

  if [[ -n "$USERNAME" || -n "$PASSWORD" ]]; then
    [[ -n "$USERNAME" && -n "$PASSWORD" ]] || die "Set both --username and --password, or neither"
    log "Setting admin credentials"
    "$SUI_BIN" admin -username "$USERNAME" -password "$PASSWORD"
  fi
}

open_firewall_ports() {
  if command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld; then
    firewall-cmd --permanent --add-port="80/tcp" || true
    firewall-cmd --permanent --add-port="${PANEL_PORT}/tcp" || true
    firewall-cmd --permanent --add-port="${SUB_PORT}/tcp" || true
    firewall-cmd --reload || true
  fi
  if command -v ufw >/dev/null 2>&1 && ufw status | grep -qi active; then
    ufw allow "80/tcp" || true
    ufw allow "${PANEL_PORT}/tcp" || true
    ufw allow "${SUB_PORT}/tcp" || true
  fi
}

show_result() {
  local proto="http"
  [[ "$SKIP_CERT" -eq 1 ]] || proto="https"

  echo
  echo -e "${green}Installation complete.${plain}"
  echo "Panel: $(format_url "$proto" "$DOMAIN" "$PANEL_PORT" "$PANEL_PATH")"
  if [[ "$SET_SUB_TLS" -eq 1 ]]; then
    echo "Subscription base: $(format_url "$proto" "$DOMAIN" "$SUB_PORT" "$SUB_PATH")"
  fi
  echo
  "$SUI_BIN" admin -show || true
  if [[ -n "$GENERATED_USERNAME" ]]; then
    echo
    echo "Generated login:"
    echo "Username: ${GENERATED_USERNAME}"
    echo "Password: ${GENERATED_PASSWORD}"
  elif [[ -n "$USERNAME" && -n "$PASSWORD" ]]; then
    echo
    echo "Configured login:"
    echo "Username: ${USERNAME}"
    echo "Password: ${PASSWORD}"
  fi
  echo
  systemctl status s-ui --no-pager -l || true
}

main() {
  log "s-ui one-click installer started"
  ensure_tools
  check_dns
  install_sui
  open_firewall_ports
  issue_cert
  configure_sui
  log "Restarting s-ui"
  systemctl daemon-reload
  systemctl enable s-ui --now
  systemctl restart s-ui
  show_result
}

main
