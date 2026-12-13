//! status-nixos-tray: a tray icon (StatusNotifierItem: KDE Plasma, or any
//! host that supports it) shown while a NixOS update is pending.
//!
//! Informational only: no menu, no actions. The NixOS module's user service
//! starts it when `status-nixos --check` finds an update and stops it once
//! you are up to date. It does no network access and no checking itself.
//!
//! Usage: status-nixos-tray FILE   (FILE holds the `--check` output)

use ksni::blocking::TrayMethods;

const TITLE: &str = "NixOS update available";
/// Breeze's update icon, the one Discover's notifier uses.
const ICON: &str = "update-low";

struct UpdateTray {
    /// Tooltip body: the `--check` lines, as SNI tooltip markup.
    description: String,
}

impl ksni::Tray for UpdateTray {
    fn id(&self) -> String {
        "status-nixos".into()
    }
    fn category(&self) -> ksni::Category {
        ksni::Category::SystemServices
    }
    fn title(&self) -> String {
        TITLE.into()
    }
    fn icon_name(&self) -> String {
        ICON.into()
    }
    fn tool_tip(&self) -> ksni::ToolTip {
        ksni::ToolTip {
            icon_name: ICON.into(),
            title: TITLE.into(),
            description: self.description.clone(),
            ..Default::default()
        }
    }
}

/// Tooltip descriptions are a subset of HTML: escape, then keep line breaks.
fn markup(text: &str) -> String {
    text.trim()
        .replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('\n', "<br>")
}

fn main() {
    let Some(path) = std::env::args().nth(1) else {
        eprintln!("usage: status-nixos-tray FILE   (FILE holds `status-nixos --check` output)");
        std::process::exit(2);
    };
    let text = std::fs::read_to_string(&path).unwrap_or_else(|e| {
        eprintln!("status-nixos-tray: cannot read {path}: {e}");
        std::process::exit(1);
    });
    let tray = UpdateTray {
        description: markup(&text),
    };
    // Wait for the panel instead of failing when started early in the session.
    let _handle = tray.assume_sni_available(true).spawn().unwrap_or_else(|e| {
        eprintln!("status-nixos-tray: cannot create the tray icon: {e}");
        std::process::exit(1);
    });
    loop {
        std::thread::park();
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn escapes_tooltip_markup() {
        assert_eq!(
            super::markup("a: x -> y\nb: <&>\n"),
            "a: x -&gt; y<br>b: &lt;&amp;&gt;"
        );
    }
}
