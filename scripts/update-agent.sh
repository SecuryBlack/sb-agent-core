#!/usr/bin/env bash
# sb-agent-core — actualiza a mano un agente ya instalado (Linux, systemd)
#
#   curl -fsSL https://raw.githubusercontent.com/securyblack/sb-agent-core/master/scripts/update-agent.sh \
#     | sudo bash -s -- <agente> [versión]
#
#   <agente>: nexus | oxipulse | ferrosentry | titanvault | cupraflow | cromoforge
#   [versión]: tag a instalar (v0.3.2); por defecto, la última publicada.
#
# Cambia solo el binario: no toca la configuración, el token ni la unidad de
# systemd (el instalador sí los reescribe). Es el camino para un agente que no
# puede actualizarse solo, como los compilados con las claves de firma
# anteriores a la rotación del 2026-12-19, que rechazan toda release nueva.
#
# Descarga el archivo de la release, comprueba su .sha256, guarda el binario
# actual como <binario>.<versión>.bak, lo sustituye y reinicia el servicio. Si
# el servicio no arranca con el binario nuevo, vuelve a poner el anterior.
set -euo pipefail

AGENT="${1:-}"
VERSION="${2:-}"

case "$AGENT" in
  nexus)       REPO="securyblack/nexus-agent";  BINARY="nexus-agent";  SERVICE="securyblack-agent" ;;
  oxipulse)    REPO="securyblack/oxi-pulse";    BINARY="oxipulse";     SERVICE="oxipulse" ;;
  ferrosentry) REPO="securyblack/ferro-sentry"; BINARY="ferro-sentry"; SERVICE="ferro-sentry" ;;
  titanvault)  REPO="securyblack/titan-vault";  BINARY="titanvault";   SERVICE="titanvault" ;;
  cupraflow)   REPO="securyblack/cupra-flow";   BINARY="cupraflow";    SERVICE="cupraflow" ;;
  cromoforge)  REPO="securyblack/cromo-forge";  BINARY="cromoforge";   SERVICE="cromoforge" ;;
  *)
    echo "Usage: update-agent.sh <nexus|oxipulse|ferrosentry|titanvault|cupraflow|cromoforge> [version]" >&2
    exit 2
    ;;
esac

SB_AGENT_LABEL="$BINARY"
LIB_URL="https://raw.githubusercontent.com/securyblack/sb-agent-core/master/scripts/install-lib.sh"
LIB_TMP="$(mktemp)"
curl -fsSL "$LIB_URL" -o "$LIB_TMP" || { echo "ERROR: could not fetch install-lib.sh from sb-agent-core" >&2; exit 1; }
# shellcheck source=/dev/null
source "$LIB_TMP"
rm -f "$LIB_TMP"

sb_require_root
sb_require_cmds curl tar systemctl sha256sum install

# El binario que arranca el servicio, no una ruta supuesta: hay instalaciones
# antiguas fuera de /usr/local/bin.
CURRENT_BIN="$(systemctl show "$SERVICE" -p ExecStart --value 2>/dev/null \
  | sed -n 's/.*path=\([^ ;]*\).*/\1/p' | head -1)"
[[ -n "$CURRENT_BIN" && -x "$CURRENT_BIN" ]] \
  || sb_die "${SERVICE}.service is not installed on this server. Use the install script instead."

OLD_VERSION="$("$CURRENT_BIN" --version 2>/dev/null | awk '{print $NF}' | head -1)"
OLD_VERSION="${OLD_VERSION:-unknown}"

TARGET="$(sb_detect_arch_linux)"
[[ -n "$VERSION" ]] || VERSION="$(sb_fetch_latest_version "$REPO")"
[[ "$VERSION" == v* ]] || VERSION="v${VERSION}"

if [[ "v${OLD_VERSION}" == "$VERSION" ]]; then
  sb_success "${BINARY} is already on ${VERSION}. Nothing to do."
  exit 0
fi

ASSET_NAME="${BINARY}-${TARGET}.tar.gz"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

sb_download_and_verify \
  "https://github.com/${REPO}/releases/download/${VERSION}/${ASSET_NAME}" "${TMP_DIR}/${ASSET_NAME}"
tar -xzf "${TMP_DIR}/${ASSET_NAME}" -C "$TMP_DIR"
NEW_BIN="${TMP_DIR}/${BINARY}"
[[ -s "$NEW_BIN" ]] || sb_die "The archive does not contain ${BINARY}"
chmod 755 "$NEW_BIN"
"$NEW_BIN" --version >/dev/null 2>&1 || sb_die "The downloaded binary does not run on this server"

BACKUP="${CURRENT_BIN}.${OLD_VERSION}.bak"
cp -p "$CURRENT_BIN" "$BACKUP"
sb_info "Previous binary (${OLD_VERSION}) kept at ${BACKUP}"

WAS_ACTIVE=0
systemctl is-active --quiet "$SERVICE" && WAS_ACTIVE=1

sb_info "Replacing ${CURRENT_BIN} and restarting ${SERVICE}…"
systemctl stop "$SERVICE" || true
install -m 755 "$NEW_BIN" "$CURRENT_BIN"

if [[ $WAS_ACTIVE -eq 0 ]]; then
  sb_success "${BINARY} updated from ${OLD_VERSION} to ${VERSION#v}. The service was stopped and stays stopped."
  exit 0
fi

systemctl start "$SERVICE" || true
sleep 5
if ! systemctl is-active --quiet "$SERVICE"; then
  sb_warn "${SERVICE} did not start with ${VERSION}. Restoring ${OLD_VERSION}…"
  systemctl stop "$SERVICE" || true
  install -m 755 "$BACKUP" "$CURRENT_BIN"
  systemctl start "$SERVICE" || true
  sb_die "Update rolled back. Check: journalctl -u ${SERVICE} -n 50"
fi

sb_success "${BINARY} updated from ${OLD_VERSION} to ${VERSION#v}. From this version on it updates itself again."
