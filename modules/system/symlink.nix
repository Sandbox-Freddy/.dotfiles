{
  lib,
  self,
  hostVariables,
  ...
}: let
  flakeRoot = toString self;

  mkOutOfStorePath = path: let
    p = toString path;
  in
    if lib.hasPrefix "${flakeRoot}/" p
    then "${hostVariables.dotfilesDir}/${lib.removePrefix "${flakeRoot}/" p}"
    else throw "mkOutOfStorePath: ${p} is not inside the flake (${flakeRoot})";
in {
  _module.args = {inherit mkOutOfStorePath;};
}
