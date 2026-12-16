# Imports every module below this directory automatically — there is no
# per-category `default.nix` to keep in sync. A module is either
#   <category>/<name>.nix              or
#   <category>/<name>/<name>.nix       (a module that ships files next to it).
# Any other file, `.nix` included, is data owned by a module and is not
# imported. configuration.nix applies the same rule when checking toggles.
#
# The flake reads from the git index, so a new module file has to be
# `git add`-ed before it is visible here.
{lib, ...}: let
  categories = lib.attrNames (lib.filterAttrs (_: type: type == "directory") (builtins.readDir ./.));

  modulesIn = category: let
    dir = ./. + "/${category}";
  in
    lib.concatLists (lib.mapAttrsToList (
      name: type:
        if type == "regular" && lib.hasSuffix ".nix" name
        then [(dir + "/${name}")]
        else if type == "directory" && builtins.pathExists (dir + "/${name}/${name}.nix")
        then [(dir + "/${name}/${name}.nix")]
        else []
    ) (builtins.readDir dir));
in {
  imports = lib.concatMap modulesIn categories;
}
