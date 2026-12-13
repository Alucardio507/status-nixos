# status-nixos
Rust CLI for [status.nixos.org](https://status.nixos.org/). It identifies your
local `nix-channel` entries, compares the running system revision with the
channel head, and prints the installed NixOS version when available.

The only network access is one HTTPS GET to `prometheus.nixos.org`: TLS 1.3
only (rustls + aws-lc-rs, post-quantum hybrid key exchange preferred, bundled
Mozilla roots), no plain HTTP, no redirects, 5 s timeout, 1 MiB response cap.

## Install / run
```sh
nix run github:Alucardio507/status-nixos           # try it
nix profile install github:Alucardio507/status-nixos
```

The flake downloads the prebuilt binary listed in `release.json`. To compile
from source instead: `nix run github:Alucardio507/status-nixos#source`.

## Usage
```sh
status-nixos              # summary box for the channel(s) you use
status-nixos --all        # ...plus the head of every other channel (-a)
status-nixos --json       # machine-readable output (all channels)
status-nixos --check      # only pending updates; exit 10 if any (see below)
status-nixos --no-color   # also honours NO_COLOR
```

### Update check (scripts)
```sh
status-nixos --check      # prints nothing if up to date, one line per channel otherwise
```
Exit codes: `0` up to date, `10` update available, `1` error (for example, no
channel detected). It compares the channel head with your `flake.lock` pin
or, for classic channels, with the running system revision.

## Update notifications (optional NixOS service)
The flake has a NixOS module. When you enable it, it shows a desktop
notification when your channel has a newer revision than you have. It is off
by default and adds nothing to your system until you set `enable = true`.

**1. Add the input** to your system flake (e.g. `/etc/nixos/flake.nix`):
```nix
{
  inputs.status-nixos.url = "github:Alucardio507/status-nixos";
  inputs.status-nixos.inputs.nixpkgs.follows = "nixpkgs";

  outputs = { nixpkgs, status-nixos, ... }: {
    nixosConfigurations.my-host = nixpkgs.lib.nixosSystem {
      modules = [
        ./configuration.nix
        status-nixos.nixosModules.default
      ];
    };
  };
}
```

**2. Enable it** in `configuration.nix`:
```nix
services.status-nixos.enable = true;
# Optional:
# services.status-nixos.interval = "daily";            # "hourly" | "daily" | "weekly"
# services.status-nixos.flake = "/home/me/nixos-config"; # if your flake.lock is not in /etc/nixos
# services.status-nixos.tray.enable = true;             # tray icon while an update is pending (Linux)
# services.status-nixos.notify = false;                 # tray icon only, no pop-up notification
```

**3. Rebuild:** `sudo nixos-rebuild switch`. `status-nixos` is also added to
your `PATH`.

How it works:
- A systemd **user** timer runs `status-nixos --check` once a day. It catches
  up once after the machine was off and waits a random delay of up to 1 h, so
  machines don't all query prometheus.nixos.org at the same moment.
- You get one notification per new channel revision, not one every day. The
  last revision you were notified about is kept in
  `~/.local/state/status-nixos/notified`.
- It also checks right after every `nixos-rebuild switch` and at login, so
  the "update available" state clears as soon as you have updated.
- No daemon: the check runs, exits and sends one small HTTPS request.

### Tray icon (optional)
With `tray.enable = true`, an icon stays in the system tray for as long as an
update is pending. Hover over it to see which channel and revisions are
involved. It is informational only: no menu and no actions. It works with KDE
Plasma and any other panel that supports StatusNotifierItem (on GNOME, that
means the AppIndicator extension).

The icon is a separate small program, `status-nixos-tray` (Linux only), so the
CLI stays free of D-Bus code. It does no network access and no checking of its
own: the check above starts it when it finds an update, stops it once you are
up to date, and it comes back at login while an update is still pending.

Check that it is set up, or run it now:
```sh
systemctl --user list-timers status-nixos   # next run
systemctl --user start status-nixos         # check now
journalctl --user -u status-nixos           # what it found
systemctl --user status status-nixos-tray   # tray icon (active = update pending)
```

To turn it off, remove the line (or set `enable = false`) and rebuild.

## Development
```sh
nix develop      # or `direnv allow`: cargo, clippy, rust-analyzer, just, ...
just             # list recipes
just run --json  # run the CLI
cargo run --features tray --bin status-nixos-tray -- FILE   # tray icon showing FILE
just check       # fmt + clippy + tests (same as the Rust CI job)
just ci          # check + `nix flake check`
just size        # binary size at opt-level z vs s
just bloat       # which crates take space in the binary
```

### Releasing
```sh
just release 0.1.4
```

Bumps `Cargo.toml`/`Cargo.lock`, runs the checks, commits, tags and pushes. The
tag triggers `release.yml`, which builds static binaries for all four platforms,
publishes a GitHub Release and commits the new `release.json` to `main`
(`git pull` afterwards).
