//! remotedisplay: the controller's own settings that the engine applies (decision 0046).
//!
//! The client's Settings sheet stores them as local options (the controller's
//! `RemoteDisplayMC_local.toml`), on unless set to `N`, so a missing or blank value keeps
//! today's behaviour. The host never reads them.

use hbb_common::config::LocalConfig;

/// "Find computers on this network": the discovery broadcast and the scan of the local
/// subnets (`lan.rs`). Off, discovery asks only Tailscale peers and the Tailscale addresses
/// this controller already knows.
pub const OPTION_LAN_SCAN: &str = "rdmc-lan-scan";

/// "Share the clipboard in sessions": how every session starts (`client.rs` `initialize`);
/// the session's own menu changes only the session in progress.
pub const OPTION_SHARE_CLIPBOARD: &str = "rdmc-share-clipboard";

/// On unless the value is exactly `N`.
fn on_unless_n(value: &str) -> bool {
    value.trim() != "N"
}

pub fn lan_scan() -> bool {
    on_unless_n(&LocalConfig::get_option(OPTION_LAN_SCAN))
}

pub fn share_clipboard() -> bool {
    on_unless_n(&LocalConfig::get_option(OPTION_SHARE_CLIPBOARD))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn settings_are_on_unless_turned_off() {
        assert!(on_unless_n(""));
        assert!(on_unless_n("Y"));
        assert!(on_unless_n("y"));
        assert!(on_unless_n("anything"));
        assert!(!on_unless_n("N"));
        assert!(!on_unless_n(" N "));
    }
}
