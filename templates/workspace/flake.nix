{
  description = "A workspace for developing Rakazo, with the upstream checkout in rakazo/";

  inputs = {
    nixos-rakazo.url = "github:Avunu/nixos-rakazo/release";
    nixpkgs.follows = "nixos-rakazo/nixpkgs";
  };

  # devenv's own tools are in its cache, not in cache.nixos.org.
  nixConfig = {
    extra-substituters = [ "https://devenv.cachix.org" ];
    extra-trusted-public-keys = [
      "devenv.cachix.org-1:w1cLUi8dv3hnoSPGAuibQv+f9TZLr6cv/Hm9XgU50cw="
    ];
  };

  outputs =
    inputs@{ nixos-rakazo, ... }:
    nixos-rakazo.lib.mkFlake { inherit inputs; } {
      imports = [ nixos-rakazo.flakeModules.default ];
      systems = [ "x86_64-linux" ];
    };
}
