{
  pkgs,
  beamPackages,
  src,
}:
let
  # Bundle deps and plugins as _checkouts so rebar3 doesn't try to fetch them
  # from the network.
  hexDeps =
    map (dep: {
      inherit (dep) app;
      src = beamPackages.fetchHex { inherit (dep) pkg version sha256; };
    }) (import ./nix/hex-deps.nix)
    ++ [
      {
        app = "rebar3_ex_doc";
        src = import ./nix/rebar3_ex_doc.nix { inherit beamPackages; };
      }
    ];

  # Copy our source code into the temporary directory where our checks will
  # take place.
  copySource = ''
    cp -r ${src} hauntstack
    chmod -R +w hauntstack
    cd hauntstack
    export HOME=$TMPDIR

    # Set up Hex dependencies and plugins as _checkouts/
    mkdir -p _checkouts
    ${pkgs.lib.concatMapStringsSep "\n" (dep: ''
      cp -r ${dep.src} _checkouts/${dep.app}
    '') hexDeps}
    chmod -R +w _checkouts/
  '';
in
{
  treefmt =
    pkgs.runCommand "Check formatting"
      {
        nativeBuildInputs = [
          pkgs.treefmt
          pkgs.nixfmt
          beamPackages.erlfmt
        ];
      }
      ''
        ${copySource}
        treefmt --ci --walk filesystem
        touch $out
      '';

  eunit =
    pkgs.runCommand "Run rebar3 eunit"
      {
        nativeBuildInputs = [
          beamPackages.erlang
          beamPackages.rebar3
        ];
      }
      ''
        ${copySource}
        rebar3 eunit
        touch $out
      '';

  dialyzer =
    pkgs.runCommand "Run rebar3 dialyzer"
      {
        nativeBuildInputs = [
          beamPackages.erlang
          beamPackages.rebar3
        ];
      }
      ''
        ${copySource}
        rebar3 dialyzer
        touch $out
      '';

  elp =
    pkgs.runCommand "Run ELP lint"
      {
        nativeBuildInputs = [
          beamPackages.erlang
          beamPackages.rebar3
          pkgs.erlang-language-platform
        ];
      }
      ''
        ${copySource}
        # Explicit JSON output makes ELP return a failure status on warnings.
        elp lint --rebar --no-connect --app hauntstack --severity warning --format json
        touch $out
      '';

  elvis =
    pkgs.runCommand "Run Elvis lint"
      {
        nativeBuildInputs = [
          beamPackages.erlang
          beamPackages.elvis-erlang
        ];
      }
      ''
        cd ${src}
        # The packaged Elvis shebang uses /usr/bin/env, which is absent in Linux sandboxes.
        escript ${beamPackages.elvis-erlang}/bin/elvis rock
        touch $out
      '';

  ct =
    pkgs.runCommand "Run rebar3 ct"
      {
        nativeBuildInputs = [
          beamPackages.erlang
          beamPackages.rebar3
        ];
      }
      ''
        ${copySource}
        rebar3 ct
        touch $out
      '';
}
