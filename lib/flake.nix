# The flake's outputs, as a flake-parts module. Nothing here names a package, a check or a
# template: they are found in pkgs/, tests/ and templates/ (lib/entries.nix), and further
# flake-parts modules in parts/.
{
  self,
  inputs,
  lib,
  ...
}:
let
  entries = import ./entries.nix lib;

  # What the modules get as the `nixosRakazo` argument. Keyed, so a host that imports both
  # the server and the client module gets it once.
  moduleArgs = {
    key = "nixos-rakazo#module-args";
    _module.args.nixosRakazo = { inherit inputs self; };
  };
in
{
  imports = lib.attrValues (entries ../parts);

  # The server is built for x86_64-linux only.
  systems = [ "x86_64-linux" ];

  flake = {
    flakeModules.default = ../modules/flake-module.nix;

    nixosModules = {
      server =
        { lib, pkgs, ... }:
        {
          key = "nixos-rakazo#server";
          imports = [
            moduleArgs
            ../modules/nixos.nix
          ];
          services.rakazo.server.upstream = lib.mkDefault inputs.rakazo;
          services.rakazo.server.package =
            lib.mkDefault
              self.packages.${pkgs.stdenv.hostPlatform.system}.server;
        };
      client = {
        key = "nixos-rakazo#client";
        imports = [
          moduleArgs
          ../modules/desktop
        ];
      };
      default = self.nixosModules.server;
    };

    lib.mkFlake = import ./mk-flake.nix self;

    # Every directory in templates/; each is a flake, which describes itself.
    templates = lib.optionalAttrs (builtins.pathExists ../templates) (
      lib.mapAttrs (name: _: {
        path = ../templates + "/${name}";
        inherit (import (../templates + "/${name}/flake.nix")) description;
      }) (lib.filterAttrs (_: type: type == "directory") (builtins.readDir ../templates))
    );
  };

  perSystem =
    { pkgs, system, ... }:
    let
      inherit (import ./packages.nix inputs pkgs) scope packages;
      # What a check in tests/ may name as an argument, besides packages and pkgs.
      testScope = scope.overrideScope (
        _: _: {
          inherit (inputs) nixpkgs;
          inherit (self) nixosModules;
          inherit system;
          # The same value the modules get, for a test of lib.mkFlake or flakeModules.
          nixosRakazo = { inherit inputs self; };
        }
      );
      checks = lib.mapAttrs (_: path: testScope.callPackage path { }) (entries ../tests);
    in
    {
      packages = packages // {
        default = packages.rakazo-check;
      };
      # Every package is built too, so its own tests and shellcheck run.
      checks = checks // lib.mapAttrs' (name: lib.nameValuePair "package-${name}") packages;
    };
}
