# flakeModules.default: the development environment for working on upstream Rakazo.
# A consumer builds its flake with nixos-rakazo.lib.mkFlake, which supplies `inputs.devenv`.
{ inputs, ... }:
{
  imports = [ inputs.devenv.flakeModule ];

  perSystem = _: {
    devenv.shells.default.imports = [ ./devenv.nix ];
  };
}
