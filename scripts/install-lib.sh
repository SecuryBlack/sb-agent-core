#!/usr/bin/env bash
# sb-agent-core — librería de instalación compartida (Linux/macOS)
#
# No se ejecuta sola. Cada install.sh de un agente (OxiPulse, FerroSentry, ...)
# la descarga y la sourcea, fija sus propias constantes/banner/config, y llama
# a estas funciones. Ver sb-agent-core/TODO.md, sección "Lo que no es Rust".
#
# Uso típico en el install.sh de un agente:
#
#   set -euo pipefail
#   SB_AGENT_LABEL="oxipulse"
#   LIB_URL="https://raw.githubusercontent.com/securyblack/sb-agent-core/master/scripts/install-lib.sh"
#   LIB_TMP="$(mktemp)"
#   curl -fsSL "$LIB_URL" -o "$LIB_TMP" && source "$LIB_TMP"
#
#   sb_require_root
#   sb_require_cmds curl tar systemctl
#   TARGET="$(sb_detect_arch_linux)"
#   VERSION="$(sb_fetch_latest_version "securyblack/oxi-pulse")"
#   TMP_DIR="$(mktemp -d); trap 'rm -rf "$TMP_DIR"' EXIT
#   sb_download_and_verify "https://github.com/.../oxipulse-${TARGET}.tar.gz" "$TMP_DIR/asset.tar.gz"
#   sb_install_binary "$TMP_DIR/asset.tar.gz" "oxipulse" "/usr/local/bin"
#   sb_write_systemd_unit "oxipulse" "OxiPulse monitoring agent" "/usr/local/bin/oxipulse"
#   sb_enable_start_service "oxipulse"

# ─── Colores (una sola vez, no pisan si el agente ya los definió) ────────────
RED="${RED:-\033[0;31m}"
GREEN="${GREEN:-\033[0;32m}"
YELLOW="${YELLOW:-\033[1;33m}"
CYAN="${CYAN:-\033[0;36m}"
BOLD="${BOLD:-\033[1m}"
RESET="${RESET:-\033[0m}"

# ─── Logging — SB_AGENT_LABEL lo fija el script del agente antes de sourcear ─
SB_AGENT_LABEL="${SB_AGENT_LABEL:-sb-agent}"

sb_info()    { echo -e "${CYAN}${BOLD}[${SB_AGENT_LABEL}]${RESET} $*"; }
sb_success() { echo -e "${GREEN}${BOLD}[${SB_AGENT_LABEL}]${RESET} $*"; }
sb_warn()    { echo -e "${YELLOW}${BOLD}[${SB_AGENT_LABEL}]${RESET} $*"; }
sb_die()     { echo -e "${RED}${BOLD}[${SB_AGENT_LABEL}] ERROR:${RESET} $*" >&2; exit 1; }

# ─── Requisitos ───────────────────────────────────────────────────────────────
sb_require_root() {
  [[ "$EUID" -ne 0 ]] && sb_die "This script must be run as root. Try: sudo bash"
  return 0
}

sb_require_cmds() {
  local cmd
  for cmd in "$@"; do
    command -v "$cmd" &>/dev/null || sb_die "Required command not found: ${cmd}"
  done
}

# ─── Arquitectura ─────────────────────────────────────────────────────────────
# Echo del target triple. El agente decide qué hacer con el valor.
sb_detect_arch_linux() {
  local arch target
  arch="$(uname -m)"
  case "$arch" in
    x86_64)          target="x86_64-unknown-linux-gnu"  ;;
    aarch64 | arm64) target="aarch64-unknown-linux-gnu" ;;
    *) sb_die "Unsupported architecture: ${arch}" ;;
  esac
  sb_info "Detected architecture: ${arch} (${target})" >&2
  echo "$target"
}

# ─── Última versión publicada en GitHub Releases ─────────────────────────────
# sb_fetch_latest_version "securyblack/oxi-pulse"
# Como en install-lib.ps1, se lee la redirección de
# github.com/<repo>/releases/latest -> .../releases/tag/<tag>, no la API: la API
# limita a 60 peticiones por hora e IP y a veces manda el JSON en una sola
# línea, que rompía el sed con el que se leía (la URL de descarga salía mal).
sb_fetch_latest_version() {
  local repo="$1" location version
  sb_info "Fetching latest release from GitHub…" >&2
  location="$(curl -fsSI -o /dev/null -w '%{redirect_url}' "https://github.com/${repo}/releases/latest")" \
    || sb_die "Could not reach GitHub. Check your internet connection."
  version="${location##*/releases/tag/}"
  [[ "$location" == */releases/tag/* && "$version" =~ ^[A-Za-z0-9._-]+$ ]] \
    || sb_die "Could not determine latest version of ${repo} (no published release?)."
  sb_info "Latest version: ${version}" >&2
  echo "$version"
}

# ─── Descarga + verificación de checksum ─────────────────────────────────────
# sb_download_and_verify "$DOWNLOAD_URL" "$OUT_FILE"
# Descarga $OUT_FILE y lo verifica contra "$DOWNLOAD_URL.sha256". Sin .sha256
# no se instala: todas las releases lo publican, así que si falta algo va mal.
sb_download_and_verify() {
  local url="$1" out="$2" asset_name
  asset_name="$(basename "$out")"

  sb_info "Downloading ${asset_name}…"
  curl -fsSL "$url" -o "$out" \
    || sb_die "Download failed. Is the release published with the expected asset name?"

  curl -fsSL "${url}.sha256" -o "${out}.sha256" 2>/dev/null \
    || sb_die "Checksum file not found (${asset_name}.sha256). Refusing to install an unverified binary."
  sb_info "Verifying checksum…"
  # El .sha256 trae el nombre del asset original; sha256sum -c compara por
  # nombre de fichero, así que hay que ejecutarlo desde el mismo directorio
  # y con el nombre que trae el checksum, no el path completo.
  (cd "$(dirname "$out")" && sha256sum -c "$(basename "${out}.sha256")" --quiet) \
    || sb_die "Checksum verification failed"
  sb_success "Checksum OK"
}

# ─── Instalación del binario desde un .tar.gz ────────────────────────────────
# sb_install_binary "$TAR_GZ_PATH" "binary_name" "/usr/local/bin"
sb_install_binary() {
  local archive="$1" binary_name="$2" install_dir="$3" extract_dir
  extract_dir="$(dirname "$archive")"

  sb_info "Installing binary to ${install_dir}/${binary_name}…"
  tar -xzf "$archive" -C "$extract_dir"
  install -m 755 "${extract_dir}/${binary_name}" "${install_dir}/${binary_name}"
  sb_success "Binary installed"
}

# ─── Unidad systemd ───────────────────────────────────────────────────────────
# Endurecimiento por agente. Todos corren como root (leen el sistema entero,
# tocan el firewall, lanzan docker...), así que no hay User= ni
# ProtectSystem/ProtectHome: eso rompería lo que hacen. Lo que sí se puede
# sin romper nada va aquí, agente a agente, con el motivo al lado:
#
#   UMask=0077        lo que crea el agente (y sus hijos) nace 0600/0700.
#                     NO en ferro-sentry ni cromoforge, que lanzan procesos
#                     cuyos ficheros tienen que leer otros usuarios:
#                     - ferro-sentry ejecuta apt-get/dnf (parches, ufw,
#                       fail2ban, unattended-upgrades) y el script de repo de
#                       CrowdSec: con 0077 el keyring y el .list quedan
#                       ilegibles para el usuario _apt y los .pyc que
#                       generan los postinst para los demás usuarios. Sus
#                       ficheros propios ya llevan modo explícito (estado
#                       0600/0700, señuelos 0644 con fchmod).
#                     - cromoforge clona el repo y genera el contexto de
#                       build en /tmp; COPY conserva los permisos, así que
#                       con 0077 la app no podría leer sus ficheros si el
#                       contenedor no corre como root.
#   StateDirectory=   systemd crea /var/lib/<dir> 0700 (y corrige el modo de
#                     uno que ya existía) antes de arrancar. Solo donde el
#                     agente guarda estado ahí.
#   NoNewPrivileges   ni el agente ni sus hijos ganan privilegios con setuid
#                     ni transiciones de AppArmor/SELinux. NO en ferro-sentry
#                     (instala paquetes: postinst que usan su/sudo o cambian
#                     de perfil) ni cromoforge (railpack/buildkit).
#   PrivateTmp        /tmp y /var/tmp propios. NO en ferro-sentry (vigila
#                     /tmp del host), cromoforge (el build en /tmp lo lee el
#                     demonio de docker, que ve el /tmp real) ni oxipulse
#                     (el namespace de montajes ensuciaría la lista de discos).
#
# Un agente nuevo que no esté en la tabla se queda solo con UMask=0077:
# añádelo aquí después de mirar qué escribe y qué lanza.
# Contrato: sb-wiki/Tecnica/Diseño - ángel de la guarda.md.
sb_systemd_hardening() {
  local service_name="$1"
  case "$service_name" in
    ferro-sentry)
      printf '%s\n' "UMask=0022" "StateDirectory=ferro-sentry" "StateDirectoryMode=0700" ;;
    cromoforge)
      printf '%s\n' "UMask=0022" "StateDirectory=cromoforge" "StateDirectoryMode=0700" ;;
    titanvault)
      printf '%s\n' "UMask=0077" "StateDirectory=titanvault" "StateDirectoryMode=0700" \
        "NoNewPrivileges=yes" "PrivateTmp=yes" ;;
    oxipulse)
      printf '%s\n' "UMask=0077" "NoNewPrivileges=yes" ;;
    cupraflow | securyblack-agent)
      printf '%s\n' "UMask=0077" "NoNewPrivileges=yes" "PrivateTmp=yes" ;;
    *)
      printf '%s\n' "UMask=0077" ;;
  esac
}

# sb_write_systemd_unit "oxipulse" "OxiPulse monitoring agent" "/usr/local/bin/oxipulse" ["/etc/oxipulse"] [restart_sec]
# SB_SYSTEMD_UNIT_DIR cambia dónde se escribe (por defecto /etc/systemd/system;
# los tests generan las unidades en un temporal).
sb_write_systemd_unit() {
  local service_name="$1" description="$2" exec_start="$3" working_dir="${4:-}" restart_sec="${5:-10}"
  local service_file="${SB_SYSTEMD_UNIT_DIR:-/etc/systemd/system}/${service_name}.service"
  local working_dir_line="" hardening
  [[ -n "$working_dir" ]] && working_dir_line="WorkingDirectory=${working_dir}"
  hardening="$(sb_systemd_hardening "$service_name")"

  sb_info "Writing systemd unit ${service_file}…"
  cat > "$service_file" <<EOF
[Unit]
Description=${description}
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=${exec_start}
Restart=always
RestartSec=${restart_sec}
${working_dir_line}
StandardOutput=journal
StandardError=journal
SyslogIdentifier=${service_name}
# Endurecimiento: ver sb_systemd_hardening en sb-agent-core/scripts/install-lib.sh
${hardening}

[Install]
WantedBy=multi-user.target
EOF
}

# enable + restart, no `enable --now`: --now no reinicia un servicio que ya
# corre, y al reinstalar seguiría el binario viejo. restart también arranca
# uno parado, así que vale igual para la primera instalación.
sb_enable_start_service() {
  local service_name="$1"
  systemctl daemon-reload
  systemctl enable "$service_name"
  systemctl restart "$service_name"
  sb_success "Service ${service_name} enabled and (re)started"
}
