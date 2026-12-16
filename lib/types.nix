# The option types and the renderer for the settings options. The server and the client
# modules share them, so both render a settings value the same way.
{ lib }:
let
  inherit (lib) types;

  # A list is joined with commas, and a bool becomes "true" or "false".
  envValue =
    v:
    if lib.isList v then
      lib.concatStringsSep "," v
    else if lib.isBool v then
      lib.boolToString v
    else
      toString v;
in
{
  # What a settings value can be: upstream reads each one from an environment variable.
  settingsType = types.attrsOf (
    types.oneOf [
      types.bool
      types.int
      types.str
      (types.listOf types.str)
    ]
  );

  inherit envValue;

  # Settings as environment variables, without the unset (null) ones.
  settingsEnv = settings: lib.mapAttrs (_: envValue) (lib.filterAttrs (_: v: v != null) settings);

  # A string, so a secret file is never copied into the world-readable Nix store.
  absolutePath = types.addCheck types.str (lib.hasPrefix "/") // {
    description = "absolute path (as a string, so the file is not copied into the Nix store)";
  };
}
