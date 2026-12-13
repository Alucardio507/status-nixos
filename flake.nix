{
  description = "CLI NixOS channel status display";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];
      forAllSystems = nixpkgs.lib.genAttrs systems;

      # Reuse nixpkgs' own instance instead of re-importing it per output.
      pkgsFor = system: nixpkgs.legacyPackages.${system};

      # release.json is written by the release workflow (.github/workflows/release.yml).
      # It holds the version plus the URL and hash of each prebuilt binary.
      release = builtins.fromJSON (builtins.readFile ./release.json);
      cargoVersion = (fromTOML (builtins.readFile ./Cargo.toml)).package.version;

      metaFor = pkgs: {
        description = "Show NixOS channel status in the terminal";
        homepage = "https://status.nixos.org/";
        license = pkgs.lib.licenses.mit;
        mainProgram = "status-nixos";
        platforms = systems;
      };

      # Builds from source with cargo. Used for development, CI, and as a
      # fallback before the first release exists.
      sourcePackageFor =
        system:
        let
          pkgs = pkgsFor system;
        in
        pkgs.rustPlatform.buildRustPackage {
          pname = "status-nixos";
          version = cargoVersion;
          # Only what cargo needs. Editing README, workflows, release.json,
          # scripts, ... does not change this source, so nothing rebuilds.
          src = pkgs.lib.fileset.toSource {
            root = ./.;
            fileset = pkgs.lib.fileset.unions [
              ./Cargo.toml
              ./Cargo.lock
              ./src
            ];
          };
          cargoLock.lockFile = ./Cargo.lock;
          # The tray icon binary (StatusNotifierItem) only makes sense on Linux.
          buildFeatures = pkgs.lib.optionals pkgs.stdenv.hostPlatform.isLinux [ "tray" ];
          # rustls' aws-lc-rs backend links nixpkgs' AWS-LC instead of
          # compiling its vendored copy.
          nativeBuildInputs = [ pkgs.pkg-config ];
          buildInputs = [ pkgs.aws-lc ];
          doCheck = true;
          meta = metaFor pkgs;
        };

      # Downloads the prebuilt binary from GitHub Releases. No compiling.
      binaryPackageFor =
        system: asset:
        let
          pkgs = pkgsFor system;
        in
        pkgs.stdenv.mkDerivation {
          pname = "status-nixos";
          version = release.version;
          src = pkgs.fetchurl { inherit (asset) url hash; };
          dontUnpack = true;
          dontConfigure = true;
          dontBuild = true;
          # Linux binaries are static (musl); do not strip/patch anything,
          # that would also break macOS code signatures.
          dontFixup = true;
          installPhase = ''
            mkdir -p $out/bin
            # status-nixos, plus status-nixos-tray on Linux
            tar -xzf $src -C $out/bin
            chmod +x $out/bin/*
          '';
          meta = (metaFor pkgs) // {
            sourceProvenance = [ pkgs.lib.sourceTypes.binaryNativeCode ];
          };
        };

      defaultPackageFor =
        system:
        if release.assets ? ${system} then
          binaryPackageFor system release.assets.${system}
        else
          sourcePackageFor system;
      # Opt-in update notifier: a systemd *user* timer runs `status-nixos
      # --check` and shows a desktop notification once per new channel head.
      nixosModule =
        {
          config,
          lib,
          pkgs,
          ...
        }:
        let
          cfg = config.services.status-nixos;
          checkArgs = lib.escapeShellArgs (
            [ "--check" ]
            ++ lib.optionals (cfg.flake != null) [
              "--flake"
              cfg.flake
            ]
          );
          # Tray icon control: systemd starts/stops the icon, it never polls.
          tray =
            verb:
            lib.optionalString cfg.tray.enable "${config.systemd.package}/bin/systemctl --user ${verb} --no-block status-nixos-tray.service";
          notify = pkgs.writeShellScript "status-nixos-notify" ''
            out=$(${lib.getExe cfg.package} ${checkArgs})
            rc=$?
            # The pending update; also what the tray icon shows.
            state="$STATE_DIRECTORY/notified"
            case $rc in
              0) # up to date
                rm -f "$state"
                ${tray "stop"}
                exit 0 ;;
              10) ;; # update available
              *) exit "$rc" ;; # error: already printed, unit shows as failed
            esac
            # Notify once per new channel head, not on every run.
            if [ -f "$state" ] && [ "$(cat "$state")" = "$out" ]; then
              ${tray "start"}
              exit 0
            fi
            echo "$out"
            printf '%s' "$out" > "$state"
            ${lib.optionalString cfg.notify ''
              ${lib.getExe' pkgs.libnotify "notify-send"} \
                --app-name=status-nixos --icon=software-update-available \
                "NixOS update available" "$out" \
                || echo "notify-send failed (no graphical session?)"
            ''}
            ${tray "restart"}
          '';
        in
        {
          options.services.status-nixos = {
            enable = lib.mkEnableOption "the status-nixos update notifier (desktop notification when your channel has a newer revision)";
            package = lib.mkOption {
              type = lib.types.package;
              default = self.packages.${pkgs.stdenv.hostPlatform.system}.default;
              defaultText = lib.literalExpression "status-nixos.packages.\${system}.default";
              description = "The status-nixos package to use.";
            };
            interval = lib.mkOption {
              type = lib.types.enum [
                "hourly"
                "daily"
                "weekly"
              ];
              default = "daily";
              description = "How often to check. Channels advance at most a few times a day.";
            };
            flake = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              example = "/home/alice/nixos-config";
              description = "flake.lock (or its directory) to detect channels from. Default: /etc/nixos, ~/.config/nixos, nix-channel, the running system.";
            };
            notify = lib.mkOption {
              type = lib.types.bool;
              default = true;
              description = "Show a desktop notification (once per new channel revision).";
            };
            tray.enable = lib.mkEnableOption "a tray icon (KDE Plasma or any StatusNotifierItem host) that stays while an update is pending; informational, no actions";
          };

          config = lib.mkIf cfg.enable {
            environment.systemPackages = [ cfg.package ];

            systemd.user.services.status-nixos = {
              description = "Check for NixOS channel updates";
              # Also check after every `nixos-rebuild switch` (which restarts
              # nixos-activation.service) and at login, so the state clears
              # as soon as you are up to date.
              wantedBy = [ "nixos-activation.service" ];
              after = [ "nixos-activation.service" ];
              # nix-channel, nixos-version, nix
              path = [ "/run/current-system/sw" ];
              serviceConfig = {
                Type = "oneshot";
                ExecStart = notify;
                StateDirectory = "status-nixos";
              };
            };

            systemd.user.timers.status-nixos = {
              description = "Check for NixOS channel updates";
              wantedBy = [ "timers.target" ];
              timerConfig = {
                OnCalendar = cfg.interval;
                Persistent = true; # catch up once after the machine was off
                RandomizedDelaySec = "1h"; # spread requests to prometheus.nixos.org
              };
            };

            # Started/stopped by the check above; also shown again at login
            # while an update is still pending.
            systemd.user.services.status-nixos-tray = lib.mkIf cfg.tray.enable {
              description = "Tray icon while a NixOS update is pending";
              wantedBy = [ "graphical-session.target" ];
              partOf = [ "graphical-session.target" ];
              after = [ "graphical-session.target" ];
              unitConfig.ConditionPathExists = "%S/status-nixos/notified";
              serviceConfig = {
                ExecStart = "${lib.getExe' cfg.package "status-nixos-tray"} %S/status-nixos/notified";
                Restart = "on-failure";
                RestartSec = "30s";
              };
            };
          };
        };
    in
    {
      nixosModules.default = nixosModule;
      nixosModules.status-nixos = nixosModule;

      packages = forAllSystems (system: rec {
        default = defaultPackageFor system;
        status-nixos = default;
        # Always compiles from source, ignoring release.json.
        source = sourcePackageFor system;
      });

      # `nix flake check`: builds from source and runs `cargo test` in the sandbox.
      checks = forAllSystems (
        system:
        {
          source = self.packages.${system}.source;
        }
        # Evaluates the NixOS module and builds its systemd user units.
        // nixpkgs.lib.optionalAttrs (nixpkgs.lib.hasSuffix "-linux" system) {
          module =
            let
              nixos = nixpkgs.lib.nixosSystem {
                modules = [
                  self.nixosModules.default
                  {
                    nixpkgs.hostPlatform = system;
                    services.status-nixos.enable = true;
                    services.status-nixos.flake = "/etc/nixos";
                    services.status-nixos.tray.enable = true;
                    boot.loader.grub.enable = false;
                    fileSystems."/".device = "none";
                    system.stateVersion = "26.05";
                  }
                ];
              };
              units = nixos.config.systemd.user.units;
            in
            (pkgsFor system).linkFarm "status-nixos-module" {
              "status-nixos.service" = units."status-nixos.service".unit;
              "status-nixos.timer" = units."status-nixos.timer".unit;
              "status-nixos-tray.service" = units."status-nixos-tray.service".unit;
            };
        }
      );

      apps = forAllSystems (system: {
        default = {
          type = "app";
          program = "${self.packages.${system}.default}/bin/status-nixos";
        };
        status-nixos = self.apps.${system}.default;
      });

      devShells = forAllSystems (
        system:
        let
          pkgs = pkgsFor system;
        in
        {
          default = pkgs.mkShell {
            packages = with pkgs; [
              cargo
              rustc
              clippy
              rustfmt
              rust-analyzer
              cargo-bloat # `just bloat`: what takes space in the binary
              just # task runner, see justfile
              git
              nixfmt
            ];
            # Lets rust-analyzer find the std sources.
            env.RUST_SRC_PATH = "${pkgs.rustPlatform.rustLibSrc}";
          };
        }
      );

      formatter = forAllSystems (system: (pkgsFor system).nixfmt);
    };
}
