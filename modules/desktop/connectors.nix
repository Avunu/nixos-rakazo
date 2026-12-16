# Connectors: MCP servers that run on the user's own machine, for bots to call. Beeper
# only, for now.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) mkOption types;
  cfg = config.services.rakazo.client.connectors.beeper;
  # The server module's state folder, if it is on this host too.
  serverStateDir =
    if config.services.rakazo.server.enable or false then
      config.services.rakazo.server.stateDir
    else
      null;

  beeper-bridge = pkgs.callPackage ../../pkgs/beeper-bridge { };

  inherit (import ../../lib/types.nix { inherit lib; }) settingsType envValue absolutePath;
in
{
  options.services.rakazo.client.connectors.beeper = {
    enable = lib.mkEnableOption ''
      the read-only Beeper bridge: an MCP server on 127.0.0.1 that lets
      bots find and read Beeper chats, with no way to send, edit or delete.
      Get its Beeper token with `sudo beeper-bridge-login`, then give
      Rakazo an HTTPS address for it with `tailscale serve`
    '';
    settings = mkOption {
      type = types.submodule {
        freeformType = settingsType;
        options = {
          BRIDGE_PORT = mkOption {
            type = types.port;
            default = 23380;
            description = "Port on 127.0.0.1 the bridge listens on.";
          };
          BEEPER_BASE_URL = mkOption {
            type = types.str;
            default = "http://127.0.0.1:23373";
            description = "Beeper Desktop API on this machine. Beeper Desktop must be running.";
          };
        };
      };
      default = { };
      description = ''
        The bridge's environment: each key is a variable the bridge reads. Defaults:
        BRIDGE_PORT 23380 and BEEPER_BASE_URL http://127.0.0.1:23373. BRIDGE_HOST is
        always 127.0.0.1, so setting it to anything else is an evaluation error.
      '';
    };
    tokenFile = mkOption {
      type = absolutePath;
      default = "${if serverStateDir != null then serverStateDir else "/var/lib/rakazo"}/beeper-token";
      defaultText = lib.literalMD "`beeper-token` in the server's `stateDir`, or in /var/lib/rakazo without the server";
      description = ''
        Beeper token with only the `read` scope, written by
        `sudo beeper-bridge-login <this path>`. The bridge refuses to start
        with any other scope, and waits (doesn't start) until the file exists.
      '';
    };
    keyFile = mkOption {
      type = types.nullOr absolutePath;
      default = null;
      example = lib.literalExpression "config.age.secrets.beeper-bridge-key.path";
      description = ''
        Key Rakazo must send to the bridge as `Authorization: Bearer <key>`:
        a root-only file, decrypted by agenix (make one with
        `openssl rand -hex 32`). Paste the same key into Rakazo's MCP
        integration as the token. Required with `enable`.
      '';
    };
    desktop = {
      enable = lib.mkEnableOption ''
        running Beeper Desktop as a user service in `user`'s graphical
        session, restarted if it stops, so the bridge always has something
        to read from. Started by hand from a launcher, Beeper dies with the
        desktop shell when a rebuild restarts it, and nothing brings it back.
        To quit it for real, `systemctl --user stop beeper-desktop`
      '';
      user = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "alice";
        description = "The user whose graphical session runs Beeper Desktop. Required with `desktop.enable`.";
      };
      package = lib.mkPackageOption pkgs "beeper" { };
    };
  };

  config = lib.mkIf cfg.enable {
    # Loopback only: the bridge is reached through `tailscale serve`, never on the network.
    services.rakazo.client.connectors.beeper.settings.BRIDGE_HOST = "127.0.0.1";

    systemd.services.beeper-bridge = {
      description = "Read-only Beeper bridge for Rakazo bots";
      wantedBy = [ "multi-user.target" ];
      after = [ "network.target" ];
      unitConfig = {
        ConditionPathExists = cfg.tokenFile;
        StartLimitIntervalSec = 0;
      };
      environment = lib.mapAttrs (_: envValue) cfg.settings;
      serviceConfig = {
        ExecStart = lib.getExe beeper-bridge;
        LoadCredential = [
          "beeper-token:${cfg.tokenFile}"
          "bridge-key:${cfg.keyFile}"
        ];
        Restart = "on-failure";
        RestartSec = 30;
        RestartPreventExitStatus = 3;
        DynamicUser = true;
        IPAddressAllow = "localhost";
        IPAddressDeny = "any";
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_UNIX"
        ];
        CapabilityBoundingSet = "";
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectKernelLogs = true;
        ProtectControlGroups = true;
        ProtectClock = true;
        ProtectHostname = true;
        RestrictNamespaces = true;
        RestrictRealtime = true;
        LockPersonality = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = [ "@system-service" ];
      };
    };

    # Tied to the graphical session like the desktop shell: it starts with the
    # session, stops at logout, and comes back if it exits for any reason.
    # The start limit stops a crash loop (or a second copy started from a
    # launcher, which exits at once) from respawning forever.
    systemd.user.services.beeper-desktop = lib.mkIf cfg.desktop.enable {
      description = "Beeper Desktop, kept running for the Rakazo Beeper bridge";
      wantedBy = [ "graphical-session.target" ];
      partOf = [ "graphical-session.target" ];
      after = [ "graphical-session.target" ];
      unitConfig = {
        ConditionUser = cfg.desktop.user;
        StartLimitIntervalSec = 120;
        StartLimitBurst = 5;
      };
      # NixOS gives units a bare PATH (coreutils and friends); Beeper needs the
      # session's tools to open links and files (xdg-open and the browser).
      environment.PATH = lib.mkForce (
        lib.concatStringsSep ":" [
          "/run/wrappers/bin"
          "/etc/profiles/per-user/${toString cfg.desktop.user}/bin"
          "/run/current-system/sw/bin"
        ]
      );
      serviceConfig = {
        # The same flag its desktop entry starts it with.
        ExecStart = "${lib.getExe cfg.desktop.package} --no-sandbox";
        Restart = "always";
        RestartSec = 5;
      };
    };

    environment.systemPackages = [ beeper-bridge ];

    # The folder the default token file is in. The server module makes it too.
    systemd.tmpfiles.rules = lib.optional (
      serverStateDir == null && dirOf cfg.tokenFile == "/var/lib/rakazo"
    ) "d /var/lib/rakazo 0755 root root -";

    services.rakazo.internal.hostCheck.args = {
      beeperBridgeUrl = "http://127.0.0.1:${toString cfg.settings.BRIDGE_PORT}";
      beeperBridgeKeyFile = if cfg.keyFile == null then "" else cfg.keyFile;
      beeperTokenFile = cfg.tokenFile;
      beeperUrl = cfg.settings.BEEPER_BASE_URL;
      beeperDesktopService = cfg.desktop.enable;
      beeperDesktopUser = cfg.desktop.user;
    };

    assertions = [
      {
        assertion = !cfg.desktop.enable || cfg.desktop.user != null;
        message = ''
          services.rakazo.client.connectors.beeper.desktop.enable needs
          services.rakazo.client.connectors.beeper.desktop.user: the user whose graphical
          session runs Beeper Desktop.
        '';
      }
      {
        assertion = cfg.keyFile != null;
        message = ''
          services.rakazo.client.connectors.beeper.enable needs
          services.rakazo.client.connectors.beeper.keyFile: a root-only key file, for example
          an agenix secret made with `openssl rand -hex 32`.
        '';
      }
      {
        assertion = cfg.keyFile == null || !(lib.hasPrefix builtins.storeDir cfg.keyFile);
        message = "services.rakazo.client.connectors.beeper.keyFile is in the Nix store, which every user can read.";
      }
    ];
  };
}
