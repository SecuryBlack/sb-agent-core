//! Auto-update desde GitHub Releases, parametrizado por repo y binario en
//! vez de copy-pasteado. Es exactamente el `updater/mod.rs` de OxiPulse con
//! las constantes convertidas en argumentos — ahí fue donde detectamos el
//! primer drift real entre agentes (`STARTUP_DELAY` 60s vs 300s sin que
//! nadie lo decidiera conscientemente).
//!
//! Solo se aceptan archivos firmados (zipsign, ed25519ph) con alguna de
//! `VERIFYING_KEYS`: los agentes corren como root, así que sin firma quien
//! comprometa la org de GitHub tendría root en todos los servidores. Las
//! claves privadas no viven en GitHub; las releases salen como borrador y se
//! firman a mano con `scripts/sign-release.sh` antes de publicarlas.
//!
//! Hay dos claves (principal y respaldo, guardada aparte) para poder rotar
//! sin dejar agentes huérfanos: si la principal se pierde o se compromete,
//! se firma con la de respaldo una release que ya trae el par nuevo, y los
//! agentes desplegados la aceptan porque confían en ambas.
//!
//! Rotación del 2026-12-19: las dos claves anteriores se perdieron a la vez
//! (ninguna filtrada), así que no hubo con qué firmar el relevo. Los agentes
//! compilados con el par antiguo no aceptan ninguna release nueva y hay que
//! reinstalarlos con su instalador, que comprueba el `.sha256` y no la firma.
//! Para que no se repita, la de respaldo no puede vivir en el mismo equipo
//! que la principal.
//!
//! Limitación conocida: el contexto firmado es solo el nombre del asset
//! (`oxipulse-x86_64-unknown-linux-gnu.tar.gz`), no la versión. Eso impide
//! cruzar binarios entre agentes o targets, pero no un downgrade: un archivo
//! antiguo firmado se puede re-publicar bajo un tag más alto. Nunca se
//! instala un tag menor o igual al actual (`is_newer`), pero el binario de
//! dentro no se comprueba contra el tag: ese hueco sigue pendiente.

use std::time::Duration;
use tracing::{error, info, warn};

/// Claves públicas ed25519 (32 bytes, tal cual las escribe `zipsign gen-key`)
/// que firman las releases. Nunca vacía: con la lista vacía `self_update` se
/// salta la verificación sin avisar (lo comprueba `tests/release_signing.rs`).
pub const VERIFYING_KEYS: [[u8; 32]; 2] = [
    // sb-release-primary
    [
        0x13, 0xbc, 0x27, 0x1d, 0x38, 0x6d, 0xd7, 0xe1, 0xcc, 0x28, 0xe4, 0xe1, 0x62, 0x44, 0xfa,
        0xa8, 0x34, 0x87, 0xde, 0xb5, 0xe4, 0x76, 0x53, 0x5a, 0x7b, 0xf4, 0xca, 0xf4, 0x77, 0xbf,
        0xba, 0xa4,
    ],
    // sb-release-backup
    [
        0x7b, 0x20, 0xd0, 0x1b, 0xa7, 0x75, 0x88, 0x12, 0xa8, 0x49, 0xba, 0x78, 0x08, 0xf5, 0x64,
        0xa3, 0x8e, 0xbb, 0x24, 0x09, 0xca, 0x8f, 0x8f, 0x67, 0x7a, 0xa4, 0x19, 0x19, 0xf3, 0x17,
        0x7d, 0x5c,
    ],
];

pub struct UpdaterConfig {
    pub github_owner: &'static str,
    pub github_repo: &'static str,
    pub bin_name: &'static str,
    pub current_version: &'static str,
    pub startup_delay: Duration,
    pub check_interval: Duration,
}

impl UpdaterConfig {
    pub fn new(
        github_owner: &'static str,
        github_repo: &'static str,
        bin_name: &'static str,
        current_version: &'static str,
    ) -> Self {
        Self {
            github_owner,
            github_repo,
            bin_name,
            current_version,
            startup_delay: Duration::from_secs(60),
            check_interval: Duration::from_secs(86_400),
        }
    }

    pub fn with_startup_delay(mut self, d: Duration) -> Self {
        self.startup_delay = d;
        self
    }

    pub fn with_check_interval(mut self, d: Duration) -> Self {
        self.check_interval = d;
        self
    }
}

/// Lanza una tarea en background que comprueba actualizaciones
/// `startup_delay` después de arrancar, y luego cada `check_interval`.
/// Si aplica una actualización, el proceso sale con código 0 para que el
/// gestor de servicios (systemd / Windows SCM) lo reinicie con el binario
/// nuevo — el reinicio en sí no es cosa de este crate, es la política de
/// `Restart=always` / `sc.exe failure` que ya configura install-lib.
pub fn start_daily_check(cfg: UpdaterConfig) {
    tokio::spawn(async move {
        tokio::time::sleep(cfg.startup_delay).await;

        loop {
            info!("checking for updates…");
            match tokio::task::spawn_blocking({
                let cfg = UpdaterConfig {
                    github_owner: cfg.github_owner,
                    github_repo: cfg.github_repo,
                    bin_name: cfg.bin_name,
                    current_version: cfg.current_version,
                    startup_delay: cfg.startup_delay,
                    check_interval: cfg.check_interval,
                };
                move || check_and_update(&cfg)
            })
            .await
            {
                Ok(Ok(true)) => {
                    info!("update applied — exiting for service restart");
                    std::process::exit(0);
                }
                Ok(Ok(false)) => info!("already on latest version"),
                Ok(Err(e)) => warn!("update check failed: {}", e),
                Err(e) => error!("update task panicked: {}", e),
            }

            tokio::time::sleep(cfg.check_interval).await;
        }
    });
}

/// Igual que la comprobación que hace el loop de fondo, pero expuesta para
/// que un agente pueda dispararla bajo demanda (p.ej. un command_type
/// `update_now` recibido por el intake, para el botón "Actualizar" de la
/// app) sin esperar al próximo `check_interval`.
pub fn check_now(cfg: &UpdaterConfig) -> Result<bool, Box<dyn std::error::Error + Send + Sync>> {
    check_and_update(cfg)
}

fn check_and_update(cfg: &UpdaterConfig) -> Result<bool, Box<dyn std::error::Error + Send + Sync>> {
    let configure = || {
        let mut b = self_update::backends::github::Update::configure();
        b.repo_owner(cfg.github_owner)
            .repo_name(cfg.github_repo)
            .bin_name(cfg.bin_name)
            .target(self_update::get_target())
            .current_version(cfg.current_version)
            // 1.x toma stdin cerrado (servicio) como "no" y aborta: sin esto no se actualiza nunca.
            .no_confirm(true)
            .verifying_keys(VERIFYING_KEYS);
        b
    };

    // Anti-rollback: elegimos nosotros la release y fijamos su tag, en vez de
    // dejar que `self_update` escoja, para que la comparación que decide qué
    // se instala sea esta y no un detalle interno de la librería.
    let releases = configure().build()?.get_latest_release()?;
    let Some(latest) = releases.latest() else { return Ok(false) };
    if !is_newer(cfg.current_version, latest.version()) {
        return Ok(false);
    }

    let status = configure().release_tag(format!("v{}", latest.version())).build()?.update()?;
    Ok(status.is_updated())
}

/// `true` solo si `candidate` es semver estrictamente mayor que `current`.
/// Versiones que no parsean cuentan como "no más nueva": nunca instalamos
/// algo que no sabemos ordenar.
fn is_newer(current: &str, candidate: &str) -> bool {
    match (semver::Version::parse(current), semver::Version::parse(candidate.trim_start_matches('v'))) {
        (Ok(cur), Ok(cand)) => cand > cur,
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::is_newer;

    #[test]
    fn only_strictly_newer_versions_install() {
        assert!(is_newer("0.3.0", "0.3.1"));
        assert!(is_newer("0.3.0", "v1.0.0"));
        assert!(is_newer("0.9.0", "0.10.0"));
        assert!(!is_newer("0.3.0", "0.3.0"));
        assert!(!is_newer("0.3.1", "0.3.0"));
        assert!(!is_newer("0.10.0", "0.9.0"));
        assert!(!is_newer("1.0.0", "1.0.0-rc.1"));
        assert!(!is_newer("0.3.0", "garbage"));
    }
}
