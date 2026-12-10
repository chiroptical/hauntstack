{ pkgs, beamPackages, ... }:
let
  beamInputs = with beamPackages; [
    erlang
    rebar3
    ex_doc
    erlfmt
    elvis-erlang
  ];
in
pkgs.mkShell {
  buildInputs =
    beamInputs
    ++ (with pkgs; [
      erlang-language-platform
      nixfmt
      treefmt
      serve
    ]);
}
