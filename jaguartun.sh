#!/usr/bin/env bash
set -euo pipefail

APP_NAME="jaguartun"
STABILITY_REV="2"
SCRIPT_PATH="/usr/local/bin/${APP_NAME}"
CONFIG_DIR="/usr/local/etc/xray"
CONFIG_FILE="${CONFIG_DIR}/config.json"
CERT_DIR="${CONFIG_DIR}/certs"
CERT_FILE="${CERT_DIR}/fullchain.pem"
KEY_FILE="${CERT_DIR}/privkey.pem"
META_FILE="${CONFIG_DIR}/${APP_NAME}.env"
SYSCTL_CONF="/etc/sysctl.d/99-jaguartun.conf"
OLD_BBR_CONF="/etc/sysctl.d/99-bbr.conf"
SYSTEMD_DROPIN_DIR="/etc/systemd/system/xray.service.d"
SYSTEMD_DROPIN_FILE="${SYSTEMD_DROPIN_DIR}/99-jaguartun.conf"
ADGUARD_DOH_URL="https+local://dns.adguard-dns.com/dns-query"
INSTALLER_URL="https://github.com/XTLS/Xray-install/raw/main/install-release.sh"
SCRIPT_URL="https://raw.githubusercontent.com/imjanindu/jaguartun/main/jaguartun.sh"

require_root() {
  if [[ "$EUID" -ne 0 ]]; then
    echo "Error: Please run this script as root (example: sudo ${APP_NAME})." >&2
    exit 1
  fi
}

prompt_input() {
  local prompt_text="$1"
  local default_val="$2"
  local input_val=""
  read -r -p "${prompt_text} [${default_val}]: " input_val
  printf '%s' "${input_val:-$default_val}"
}

urlencode() {
  local LC_ALL=C
  local raw="$1"
  local encoded=""
  local i char
  for (( i = 0; i < ${#raw}; i++ )); do
    char="${raw:i:1}"
    case "$char" in
      [a-zA-Z0-9.~_-]) encoded+="$char" ;;
      *)
        printf -v char '%%%02X' "'$char"
        encoded+="$char"
        ;;
    esac
  done
  printf '%s' "$encoded"
}

format_uri_host() {
  local host="$1"
  if [[ "$host" == *:* && "$host" != \[*\] ]]; then
    printf '[%s]' "$host"
  else
    printf '%s' "$host"
  fi
}

strip_brackets() {
  local val="$1"
  val="${val#[}"
  val="${val%]}"
  printf '%s' "$val"
}

install_dependencies() {
  local missing=()
  command -v curl >/dev/null 2>&1 || missing+=("curl")
  command -v openssl >/dev/null 2>&1 || missing+=("openssl")
  command -v awk >/dev/null 2>&1 || missing+=("gawk")

  if [[ "${#missing[@]}" -eq 0 ]]; then
    return
  fi

  if command -v apt-get >/dev/null 2>&1; then
    echo "Installing required packages: ${missing[*]} ca-certificates..."
    apt-get update -y
    apt-get install -y "${missing[@]}" ca-certificates
  else
    echo "Error: Missing required tools: ${missing[*]}. Install them and re-run." >&2
    exit 1
  fi
}

install_xray_core() {
  echo "Installing official Xray-core (without GeoData)..."
  bash -c "$(curl -fsSL "${INSTALLER_URL}")" @ install --without-geodata
}

apply_kernel_stability() {
  modprobe tcp_bbr 2>/dev/null || true
  modprobe sch_fq 2>/dev/null || true

  local available_cc
  available_cc=$(sysctl -n net.ipv4.tcp_available_congestion_control 2>/dev/null || echo "")

  rm -f "${OLD_BBR_CONF}"

  {
    echo "# jaguartun network and upload stability tuning"
    if [[ " ${available_cc} " == *" bbr "* ]]; then
      echo "net.core.default_qdisc = fq"
      echo "net.ipv4.tcp_congestion_control = bbr"
    fi
    echo "net.ipv4.tcp_mtu_probing = 1"
    echo "net.ipv4.tcp_slow_start_after_idle = 0"
    echo "net.ipv4.tcp_keepalive_time = 60"
    echo "net.ipv4.tcp_keepalive_intvl = 15"
    echo "net.ipv4.tcp_keepalive_probes = 5"
    echo "net.ipv4.tcp_fin_timeout = 15"
    echo "net.ipv4.tcp_tw_reuse = 1"
    echo "net.core.somaxconn = 4096"
    echo "net.ipv4.tcp_max_syn_backlog = 4096"
    echo "net.core.netdev_max_backlog = 4096"
    echo "net.core.rmem_max = 16777216"
    echo "net.core.wmem_max = 16777216"
    echo "net.ipv4.tcp_rmem = 4096 87380 16777216"
    echo "net.ipv4.tcp_wmem = 4096 65536 16777216"
    echo "net.ipv4.tcp_notsent_lowat = 16384"
  } > "${SYSCTL_CONF}"

  if sysctl -e -p "${SYSCTL_CONF}" >/dev/null 2>&1; then
    echo "Kernel stability applied: $(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo unknown) (qdisc: $(sysctl -n net.core.default_qdisc 2>/dev/null || echo unknown), MTU probing: $(sysctl -n net.ipv4.tcp_mtu_probing 2>/dev/null || echo unknown))."
  else
    echo "Warning: Could not apply all kernel parameters in ${SYSCTL_CONF}."
  fi
}

apply_systemd_stability() {
  mkdir -p "${SYSTEMD_DROPIN_DIR}"
  cat > "${SYSTEMD_DROPIN_FILE}" <<EOF
[Service]
LimitNOFILE=65535
Restart=on-failure
RestartSec=3s
EOF
  systemctl daemon-reload 2>/dev/null || true
}

generate_leaf_cert() {
  local raw_sni="$1"
  local clean_sni
  clean_sni=$(strip_brackets "$raw_sni")

  local san_entry="DNS:${clean_sni}"
  if [[ "$clean_sni" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ || "$clean_sni" == *:* ]]; then
    san_entry="IP:${clean_sni}"
  fi

  local ext_cfg
  ext_cfg=$(mktemp)

  cat > "${ext_cfg}" <<EOF
[req]
distinguished_name = req_dn
x509_extensions = v3_leaf
prompt = no

[req_dn]
CN = ${clean_sni}

[v3_leaf]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = ${san_entry}
subjectKeyIdentifier = hash
EOF

  mkdir -p "${CERT_DIR}"
  if ! openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
    -keyout "${KEY_FILE}" \
    -out "${CERT_FILE}" \
    -days 3650 -nodes \
    -config "${ext_cfg}" \
    -extensions v3_leaf; then
    rm -f "${ext_cfg}"
    echo "Error: Failed to generate self-signed TLS leaf certificate." >&2
    exit 1
  fi
  rm -f "${ext_cfg}"

  local xray_group
  xray_group=$(id -gn xray 2>/dev/null || echo "nobody")
  chown -R root:"${xray_group}" "${CERT_DIR}"
  chmod 750 "${CERT_DIR}"
  chmod 640 "${KEY_FILE}" "${CERT_FILE}"
}

get_cert_sha256_hex() {
  openssl x509 -noout -fingerprint -sha256 -in "${CERT_FILE}" \
    | awk -F= '{print $2}' \
    | tr -d ':' \
    | tr '[:upper:]' '[:lower:]' \
    | tr -d '[:space:]'
}

get_spki_sha256_b64() {
  openssl x509 -in "${CERT_FILE}" -pubkey -noout \
    | openssl pkey -pubin -outform der \
    | openssl dgst -sha256 -binary \
    | openssl enc -base64 \
    | tr -d '[:space:]'
}

cert_is_leaf() {
  if [[ ! -f "${CERT_FILE}" ]]; then
    return 1
  fi
  local ext_out
  ext_out=$(openssl x509 -in "${CERT_FILE}" -noout -ext basicConstraints 2>/dev/null || true)
  [[ "$ext_out" == *"CA:FALSE"* ]]
}

adblock_is_enabled() {
  [[ -f "${CONFIG_FILE}" ]] && grep -q 'dns.adguard-dns.com' "${CONFIG_FILE}"
}

write_xray_config() {
  local port="$1"
  local uuid="$2"
  local ws_path="$3"
  local adblock="${4:-false}"

  mkdir -p "${CONFIG_DIR}"

  if [[ "${adblock}" == "true" ]]; then
    cat > "${CONFIG_FILE}" <<EOF
{
  "log": {
    "access": "none",
    "loglevel": "warning"
  },
  "policy": {
    "levels": {
      "0": {
        "handshake": 10,
        "connIdle": 300,
        "uplinkOnly": 5,
        "downlinkOnly": 5
      }
    }
  },
  "dns": {
    "servers": [
      "${ADGUARD_DOH_URL}"
    ]
  },
  "inbounds": [
    {
      "port": ${port},
      "protocol": "vless",
      "settings": {
        "clients": [
          {
            "id": "${uuid}"
          }
        ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "ws",
        "security": "tls",
        "tlsSettings": {
          "alpn": [
            "http/1.1"
          ],
          "certificates": [
            {
              "certificateFile": "${CERT_FILE}",
              "keyFile": "${KEY_FILE}"
            }
          ]
        },
        "wsSettings": {
          "path": "${ws_path}",
          "heartbeatPeriod": 30
        },
        "sockopt": {
          "tcpKeepAliveIdle": 60,
          "tcpKeepAliveInterval": 15
        }
      },
      "sniffing": {
        "enabled": true,
        "destOverride": [
          "http",
          "tls",
          "quic"
        ]
      }
    }
  ],
  "outbounds": [
    {
      "protocol": "freedom",
      "tag": "direct",
      "settings": {
        "domainStrategy": "UseIP"
      }
    }
  ]
}
EOF
  else
    cat > "${CONFIG_FILE}" <<EOF
{
  "log": {
    "access": "none",
    "loglevel": "warning"
  },
  "policy": {
    "levels": {
      "0": {
        "handshake": 10,
        "connIdle": 300,
        "uplinkOnly": 5,
        "downlinkOnly": 5
      }
    }
  },
  "inbounds": [
    {
      "port": ${port},
      "protocol": "vless",
      "settings": {
        "clients": [
          {
            "id": "${uuid}"
          }
        ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "ws",
        "security": "tls",
        "tlsSettings": {
          "alpn": [
            "http/1.1"
          ],
          "certificates": [
            {
              "certificateFile": "${CERT_FILE}",
              "keyFile": "${KEY_FILE}"
            }
          ]
        },
        "wsSettings": {
          "path": "${ws_path}",
          "heartbeatPeriod": 30
        },
        "sockopt": {
          "tcpKeepAliveIdle": 60,
          "tcpKeepAliveInterval": 15
        }
      }
    }
  ],
  "outbounds": [
    {
      "protocol": "freedom",
      "tag": "direct"
    }
  ]
}
EOF
  fi

  local xray_group
  xray_group=$(id -gn xray 2>/dev/null || echo "nobody")
  chown root:"${xray_group}" "${CONFIG_FILE}"
  chmod 640 "${CONFIG_FILE}"
}

write_meta() {
  {
    printf 'SERVER_IP=%q\n' "$1"
    printf 'SNI_HOST=%q\n' "$2"
    printf 'PORT=%q\n' "$3"
    printf 'WS_PATH=%q\n' "$4"
    printf 'REMARK=%q\n' "$5"
    printf 'UUID=%q\n' "$6"
    printf 'CERT_SHA256=%q\n' "$7"
    printf 'SPKI_SHA256=%q\n' "$8"
    printf 'ADBLOCK_ENABLED=%q\n' "${9:-false}"
    printf 'STABILITY_REV=%q\n' "${10:-0}"
  } > "${META_FILE}"
  chmod 600 "${META_FILE}"
}

load_meta() {
  if [[ ! -f "${META_FILE}" ]]; then
    echo "No configuration metadata found. Run Reconfigure first."
    return 1
  fi
  # shellcheck disable=SC1090
  source "${META_FILE}"

  if [[ -f "${CERT_FILE}" ]]; then
    if [[ -z "${CERT_SHA256:-}" ]]; then
      CERT_SHA256=$(get_cert_sha256_hex)
    fi
    if [[ -z "${SPKI_SHA256:-}" ]]; then
      SPKI_SHA256=$(get_spki_sha256_b64)
    fi
  fi

  if [[ -z "${ADBLOCK_ENABLED:-}" ]]; then
    if adblock_is_enabled; then
      ADBLOCK_ENABLED="true"
    else
      ADBLOCK_ENABLED="false"
    fi
  fi

  STABILITY_REV="${STABILITY_REV:-0}"
}

run_stability_tuning() {
  apply_kernel_stability
  apply_systemd_stability

  if [[ ! -f "${META_FILE}" ]]; then
    return 0
  fi

  load_meta || return 0

  local backup_cfg
  backup_cfg=$(mktemp)
  if [[ -f "${CONFIG_FILE}" ]]; then
    cp -a "${CONFIG_FILE}" "${backup_cfg}"
  fi

  write_xray_config "${PORT}" "${UUID}" "${WS_PATH}" "${ADBLOCK_ENABLED}"

  if ! /usr/local/bin/xray run -test -config "${CONFIG_FILE}" >/dev/null 2>&1; then
    echo "Warning: Tuned Xray config failed validation. Restoring previous config." >&2
    if [[ -s "${backup_cfg}" ]]; then
      mv "${backup_cfg}" "${CONFIG_FILE}"
    else
      rm -f "${backup_cfg}"
    fi
    return 1
  fi
  rm -f "${backup_cfg}"

  write_meta "${SERVER_IP}" "${SNI_HOST}" "${PORT}" "${WS_PATH}" "${REMARK}" "${UUID}" "${CERT_SHA256}" "${SPKI_SHA256}" "${ADBLOCK_ENABLED}" "${STABILITY_REV}"
  systemctl restart xray
  echo "Xray stability config applied (UUID, certificate, and AdBlock state preserved)."
}

configure_vless() {
  echo ""
  echo "=== ${APP_NAME} Minimal VLESS Setup ==="
  echo "Press Enter to accept the default value in brackets."
  echo ""

  local detected_ip
  detected_ip=$(curl -4 -fsS --max-time 5 https://api.ipify.org 2>/dev/null || echo "")

  local server_ip=""
  while true; do
    if [[ -n "$detected_ip" ]]; then
      server_ip=$(prompt_input "Server Public IP or Domain" "$detected_ip")
    else
      read -r -p "Server Public IP or Domain: " server_ip
    fi
    if [[ -n "$server_ip" && "$server_ip" != *[[:space:]\"\'\\]* ]]; then
      break
    fi
    echo "Enter a valid IP address or domain name without spaces or quotes."
  done

  local sni_host=""
  while true; do
    sni_host=$(prompt_input "SNI Host" "teams.live.com")
    if [[ -n "$sni_host" && "$sni_host" != *[[:space:]\"\'\\]* ]]; then
      break
    fi
    echo "Enter a valid SNI hostname without spaces or quotes."
  done

  local port=""
  while true; do
    port=$(prompt_input "Listen Port" "443")
    if [[ "$port" =~ ^[0-9]+$ ]] && (( port >= 1 && port <= 65535 )); then
      break
    fi
    echo "Invalid port. Enter a number between 1 and 65535."
  done

  local ws_path=""
  while true; do
    ws_path=$(prompt_input "WebSocket Path" "/")
    if [[ "${ws_path:0:1}" != "/" ]]; then
      ws_path="/${ws_path}"
    fi
    if [[ "$ws_path" != *[[:space:]\"\'\\]* ]]; then
      break
    fi
    echo "Invalid path. Avoid spaces and quotes."
  done

  local remark
  remark=$(prompt_input "Account Remark / Name" "${APP_NAME}")
  remark="${remark// /-}"

  local uuid=""
  while true; do
    local custom_uuid
    custom_uuid=$(prompt_input "UUID (leave as auto to generate)" "auto")
    if [[ "$custom_uuid" == "auto" ]]; then
      uuid=$(/usr/local/bin/xray uuid)
      break
    elif [[ "$custom_uuid" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]; then
      uuid="$custom_uuid"
      break
    fi
    echo "Invalid UUID format. Use auto or a standard 36-character UUID."
  done

  echo ""
  echo "Generating 10-year self-signed ECDSA leaf certificate (CA:FALSE) for ${sni_host}..."
  generate_leaf_cert "${sni_host}"

  local cert_sha256 spki_sha256
  cert_sha256=$(get_cert_sha256_hex)
  spki_sha256=$(get_spki_sha256_b64)

  local adblock_enabled="false"

  echo "Writing optimized Xray-core configuration (AdBlock disabled by default)..."
  write_xray_config "${port}" "${uuid}" "${ws_path}" "${adblock_enabled}"
  write_meta "${server_ip}" "${sni_host}" "${port}" "${ws_path}" "${remark}" "${uuid}" "${cert_sha256}" "${spki_sha256}" "${adblock_enabled}" "${STABILITY_REV}"

  echo "Applying TCP BBR and upload stability tuning..."
  apply_kernel_stability
  apply_systemd_stability

  echo "Validating configuration and starting Xray..."
  /usr/local/bin/xray run -test -config "${CONFIG_FILE}"
  systemctl enable xray >/dev/null 2>&1
  systemctl restart xray

  echo ""
  echo "Setup complete."
  show_links
}

apply_optimizations() {
  echo ""
  echo "=== Applying Performance & Stability Optimizations ==="
  run_stability_tuning
  echo ""
}

toggle_adblock() {
  load_meta || return

  local prev_state="${ADBLOCK_ENABLED}"
  local next_state="true"
  if [[ "${prev_state}" == "true" ]]; then
    next_state="false"
  fi

  echo ""
  if [[ "${next_state}" == "true" ]]; then
    echo "Enabling server-side AdBlock (AdGuard Public DNS DoH)..."
  else
    echo "Disabling server-side AdBlock..."
  fi

  write_xray_config "${PORT}" "${UUID}" "${WS_PATH}" "${next_state}"

  if ! /usr/local/bin/xray run -test -config "${CONFIG_FILE}" >/dev/null 2>&1; then
    echo "Error: Config validation failed. Rolling back to previous state." >&2
    write_xray_config "${PORT}" "${UUID}" "${WS_PATH}" "${prev_state}"
    return 1
  fi

  ADBLOCK_ENABLED="${next_state}"
  write_meta "${SERVER_IP}" "${SNI_HOST}" "${PORT}" "${WS_PATH}" "${REMARK}" "${UUID}" "${CERT_SHA256}" "${SPKI_SHA256}" "${ADBLOCK_ENABLED}" "${STABILITY_REV}"
  systemctl restart xray

  if [[ "${ADBLOCK_ENABLED}" == "true" ]]; then
    echo "Server-side AdBlock is now ENABLED (AdGuard DNS DoH + sniffing)."
    echo "Blocks general web/app ads and trackers. Does not block YouTube app video ads."
  else
    echo "Server-side AdBlock is now DISABLED (default routing restored)."
  fi
  echo "Your UUID, certificate, and client links were not changed."
  echo ""
}

show_links() {
  load_meta || return

  local uri_host enc_sni enc_alpn enc_path enc_remark
  uri_host=$(format_uri_host "${SERVER_IP}")
  enc_sni=$(urlencode "${SNI_HOST}")
  enc_alpn=$(urlencode "http/1.1")
  enc_path=$(urlencode "${WS_PATH}")
  enc_remark=$(urlencode "${REMARK}")

  local xray_link="vless://${UUID}@${uri_host}:${PORT}?security=tls&sni=${enc_sni}&alpn=${enc_alpn}&fp=chrome&type=ws&path=${enc_path}&encryption=none&pcs=${CERT_SHA256}#${enc_remark}"
  local fallback_link="vless://${UUID}@${uri_host}:${PORT}?security=tls&sni=${enc_sni}&alpn=${enc_alpn}&allowInsecure=1&fp=chrome&type=ws&path=${enc_path}&encryption=none#${enc_remark}-sb"

  echo ""
  echo "------------------------------------------------------------"
  echo "Server IP     : ${SERVER_IP}"
  echo "Port          : ${PORT}"
  echo "SNI           : ${SNI_HOST}"
  echo "WS Path       : ${WS_PATH}"
  echo "UUID          : ${UUID}"
  echo "Cert SHA-256  : ${CERT_SHA256}"
  echo "SPKI Base64   : ${SPKI_SHA256}"
  echo "------------------------------------------------------------"
  echo ""
  echo "[1] Modern Pinned Link (Xray-core v26+, v2rayN, v2rayNG):"
  echo "${xray_link}"
  echo ""
  echo "[2] Fallback Link (Sing-box / clients without pcs URI mapping):"
  echo "${fallback_link}"
  echo ""
  echo "Tip: For strict pinned TLS on Sing-box TUN clients, use menu option 2."
  if ! cert_is_leaf; then
    echo "Warning: Existing cert is not CA:FALSE. Run menu option 10 to regenerate."
  fi
  echo ""
}

show_singbox_json() {
  load_meta || return

  local clean_server
  clean_server=$(strip_brackets "${SERVER_IP}")

  echo ""
  echo "=== Sing-box Pinned VLESS Outbound (1.13 / 1.14+) ==="
  echo "Paste this object into your client's \"outbounds\" array (no insecure flag needed)."
  echo ""
  cat <<EOF
{
  "type": "vless",
  "tag": "${REMARK}",
  "server": "${clean_server}",
  "server_port": ${PORT},
  "uuid": "${UUID}",
  "tls": {
    "enabled": true,
    "server_name": "${SNI_HOST}",
    "alpn": [
      "http/1.1"
    ],
    "utls": {
      "enabled": true,
      "fingerprint": "chrome"
    },
    "certificate_public_key_sha256": [
      "${SPKI_SHA256}"
    ]
  },
  "transport": {
    "type": "ws",
    "path": "${WS_PATH}"
  }
}
EOF
  echo ""
}

check_status() {
  echo ""
  echo "=== Service Status ==="
  if [[ -x /usr/local/bin/xray ]]; then
    local xray_ver
    xray_ver=$(/usr/local/bin/xray version 2>/dev/null || true)
    printf '%s\n' "${xray_ver%%$'\n'*}"
  else
    echo "Xray binary not found."
  fi
  echo "Systemd state : $(systemctl is-active xray 2>/dev/null || true)"
  echo "TCP BBR       : $(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo unknown) (qdisc: $(sysctl -n net.core.default_qdisc 2>/dev/null || echo unknown))"

  if [[ -f "${SYSCTL_CONF}" && -f "${SYSTEMD_DROPIN_FILE}" ]]; then
    echo "Stability     : tuned (MTU probing: $(sysctl -n net.ipv4.tcp_mtu_probing 2>/dev/null || echo unknown), WS heartbeat: 30s, FD: 65535)"
  else
    echo "Stability     : default (run option 6 to apply)"
  fi

  if [[ -f "${CONFIG_FILE}" ]] && grep -q '"access": "none"' "${CONFIG_FILE}"; then
    echo "Access log    : disabled (optimized)"
  else
    echo "Access log    : default (run option 6 to disable)"
  fi

  if adblock_is_enabled; then
    echo "AdBlock DNS   : enabled (AdGuard DoH)"
  else
    echo "AdBlock DNS   : disabled (default)"
  fi

  if [[ -f "${CERT_FILE}" ]]; then
    local expiry
    expiry=$(openssl x509 -enddate -noout -in "${CERT_FILE}" 2>/dev/null | cut -d= -f2 || echo "unknown")
    echo "Cert expires  : ${expiry}"
    if cert_is_leaf; then
      echo "Cert profile  : CA:FALSE leaf (Xray v26+ pinned compatible)"
    else
      echo "Cert profile  : WARNING - CA:TRUE (regenerate via option 10)"
    fi
  else
    echo "Cert status   : Missing (${CERT_FILE})"
  fi

  if [[ -f "${META_FILE}" ]]; then
    # shellcheck disable=SC1090
    source "${META_FILE}"
    echo ""
    echo "Listening socket on port ${PORT}:"
    if command -v ss >/dev/null 2>&1; then
      ss -tulpn 2>/dev/null | grep ":${PORT} " || echo "Nothing is listening on port ${PORT}."
    else
      echo "Command 'ss' not available. Install iproute2 to inspect sockets."
    fi
  fi
  echo ""
}

update_core() {
  echo ""
  echo "Updating Xray-core..."
  bash -c "$(curl -fsSL "${INSTALLER_URL}")" @ install --without-geodata
  if [[ -f "${CONFIG_FILE}" ]]; then
    echo "Validating existing config against updated binary..."
    /usr/local/bin/xray run -test -config "${CONFIG_FILE}"
  fi
  systemctl restart xray
  echo "Update complete. Current state: $(systemctl is-active xray 2>/dev/null || true)"
  local xray_ver
  xray_ver=$(/usr/local/bin/xray version 2>/dev/null || true)
  printf '%s\n' "${xray_ver%%$'\n'*}"
  echo ""
}

update_script() {
  echo ""
  echo "Downloading latest ${APP_NAME} from:"
  echo "  ${SCRIPT_URL}"

  local tmp_script
  tmp_script=$(mktemp)

  if ! curl -fsSL --max-time 15 "${SCRIPT_URL}" -o "${tmp_script}"; then
    rm -f "${tmp_script}"
    echo "Error: Download failed. Existing script was not modified."
    return
  fi

  local first_line=""
  IFS= read -r first_line < "${tmp_script}" || true
  if [[ "$first_line" != "#!/usr/bin/env bash" ]] || ! bash -n "${tmp_script}" 2>/dev/null; then
    rm -f "${tmp_script}"
    echo "Error: Downloaded file failed bash validation. Existing script was not modified."
    return
  fi

  install -m 755 "${tmp_script}" "${SCRIPT_PATH}"
  rm -f "${tmp_script}"
  echo "${APP_NAME} updated successfully. Reloading and applying stability tuning..."
  echo ""
  exec "${SCRIPT_PATH}" --post-update
}

restart_service() {
  echo "Restarting Xray..."
  systemctl restart xray
  echo "Service state: $(systemctl is-active xray 2>/dev/null || true)"
  echo ""
}

view_logs() {
  echo ""
  echo "=== Last 25 Xray Log Lines ==="
  journalctl -u xray -n 25 --no-pager || true
  echo ""
}

uninstall_all() {
  echo ""
  read -r -p "Remove Xray-core, your config, certificates, and ${APP_NAME}? [y/N]: " confirm
  if [[ "${confirm,,}" != "y" ]]; then
    echo "Uninstall cancelled."
    return
  fi

  bash -c "$(curl -fsSL "${INSTALLER_URL}")" @ remove --purge || true
  rm -rf "${CONFIG_DIR}"
  rm -f "${SCRIPT_PATH}" "${SYSCTL_CONF}" "${OLD_BBR_CONF}" "${SYSTEMD_DROPIN_FILE}"
  rmdir "${SYSTEMD_DROPIN_DIR}" 2>/dev/null || true
  systemctl daemon-reload 2>/dev/null || true
  echo "Xray-core and ${APP_NAME} have been completely removed."
  exit 0
}

show_menu() {
  while true; do
    local adblock_tag="OFF"
    if adblock_is_enabled; then
      adblock_tag="ON"
    fi

    echo "=========================================="
    echo "        jaguartun Minimal Manager"
    echo "=========================================="
    echo "[ Credentials & Status ]"
    echo " 1) Show VLESS Links (Xray v26+ & Fallback)"
    echo " 2) Show Sing-box Pinned Outbound JSON"
    echo " 3) Check Service, Cert & BBR Status"
    echo ""
    echo "[ Updates ]"
    echo " 4) Update Xray-core"
    echo " 5) Update jaguartun Script"
    echo ""
    echo "[ Maintenance ]"
    echo " 6) Enable TCP BBR & Optimize Config"
    echo " 7) Toggle Server AdBlock (AdGuard DNS) [${adblock_tag}]"
    echo " 8) Restart Service"
    echo " 9) View Recent Logs"
    echo "10) Reconfigure Account"
    echo "11) Uninstall"
    echo " 0) Exit"
    echo "=========================================="
    read -r -p "Select an option [0-11]: " choice

    case "$choice" in
      1) show_links ;;
      2) show_singbox_json ;;
      3) check_status ;;
      4) update_core ;;
      5) update_script ;;
      6) apply_optimizations ;;
      7) toggle_adblock ;;
      8) restart_service ;;
      9) view_logs ;;
      10) configure_vless ;;
      11) uninstall_all ;;
      0) exit 0 ;;
      *) echo "Invalid option. Choose between 0 and 11." ;;
    esac
  done
}

main() {
  require_root
  local mode="${1:-}"

  if [[ ! -f "${CONFIG_FILE}" || ! -f "${META_FILE}" ]]; then
    install_dependencies
    install_xray_core
    configure_vless
  else
    local current_rev="0"
    if [[ -f "${META_FILE}" ]]; then
      # shellcheck disable=SC1090
      current_rev=$(source "${META_FILE}" 2>/dev/null && printf '%s' "${STABILITY_REV:-0}" || echo "0")
    fi

    if [[ "${mode}" == "--post-update" || "${current_rev}" != "${STABILITY_REV}" || ! -f "${SYSCTL_CONF}" || ! -f "${SYSTEMD_DROPIN_FILE}" ]]; then
      echo ""
      echo "Applying automatic network and upload stability tuning..."
      run_stability_tuning
      echo ""
    fi
  fi

  show_menu
}

main "$@"