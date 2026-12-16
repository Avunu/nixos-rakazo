# A Cloudflare tunnel to the web UI, through NixOS's own services.cloudflared. TLS ends at
# Cloudflare, nothing is opened on this host, and `publicUrl` follows the host name.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  server = import ../../lib/server.nix { inherit config lib pkgs; };
  cfg = config.services.rakazo.server;
  inherit (lib) mkOption types;
  inherit (server) absolutePath;
in
{
  options.services.rakazo.server.cloudflare = {
    enable = lib.mkEnableOption "a Cloudflare tunnel to Rakazo's web UI";
    tunnel = mkOption {
      type = types.str;
      example = "00000000-0000-0000-0000-000000000000";
      description = "The tunnel's UUID (or name), as `services.cloudflared.tunnels` keys it.";
    };
    credentialsFile = mkOption {
      type = absolutePath;
      example = "/run/secrets/cloudflared.json";
      description = ''
        The tunnel's credentials JSON, outside the Nix store. systemd hands it to
        cloudflared, so it can stay readable by root only.
      '';
    };
    hostname = mkOption {
      type = types.str;
      example = "rakazo.example.com";
      description = ''
        The public host name. Point its DNS record at the tunnel
        (`<tunnel>.cfargotunnel.com`).
      '';
    };
  };

  config = lib.mkIf (cfg.enable && cfg.cloudflare.enable) {
    services.rakazo.server.publicUrl = lib.mkDefault "https://${cfg.cloudflare.hostname}";

    services.cloudflared = {
      enable = true;
      tunnels.${cfg.cloudflare.tunnel} = {
        inherit (cfg.cloudflare) credentialsFile;
        default = "http_status:404";
        ingress.${cfg.cloudflare.hostname} =
          if cfg.webSocketPath != "" then
            "unix:${cfg.webSocketPath}"
          else
            "http://127.0.0.1:${toString cfg.webPort}";
      };
    };

    # The connector runs as a dynamic user, so it reaches the web socket (group rakazo-web,
    # see modules/nixos.nix) through a supplementary group.
    systemd.services = lib.mkIf (cfg.webSocketPath != "") {
      "cloudflared-tunnel-${cfg.cloudflare.tunnel}".serviceConfig.SupplementaryGroups = [
        "rakazo-web"
      ];
    };

    assertions = [
      {
        assertion = !(lib.hasPrefix builtins.storeDir cfg.cloudflare.credentialsFile);
        message = "services.rakazo.server.cloudflare.credentialsFile is in the Nix store, which every user can read.";
      }
    ];
  };
}
