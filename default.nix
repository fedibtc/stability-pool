# Nix entrypoint for Fedi stability pool Fedimint module (npins-only, zero flakes).
{
  system ? builtins.currentSystem,
  sources ? import ./npins,
  inputs ? null,
}:

let
  flakeCompat = if inputs != null then inputs.flakeCompat else import sources.flake-compat;
  callFlake =
    src:
    (flakeCompat {
      src =
        (builtins.removeAttrs src [ "__functor" ])
        // (
          if src ? revision then
            {
              rev = src.revision;
              shortRev = builtins.substring 0 7 src.revision;
            }
          else
            { }
        );
    }).defaultNix;

  pkgs = import sources.nixpkgs { inherit system; };
  flakebox = if inputs != null then inputs.flakebox else callFlake sources.flakebox;

  projectName = "fedi-stability-pool";

  flakeboxLib = flakebox.lib.mkLib pkgs {
    config = {
      github.ci.buildOutputs = [ ".#ci.workspace" ];
      just.rules.watch.enable = false;
      rootDir.".envrc".text = pkgs.lib.mkAfter ''
        source_env_if_exists .envrc.local
      '';
      # The stock hook also checks .config/flakebox/shellHook.sh, which
      # flakebox generates with an unused variable (SC2034) at this pin.
      # Skip the generated files; check every other shell script.
      git.pre-commit.hooks.shellcheck = pkgs.lib.mkForce ''
        shellcheck_paths=()
        while IFS= read -r path; do
          if [[ "$path" == *.sh ]] && [[ "$path" != .config/flakebox/* ]]; then
            shellcheck_paths+=("$path")
          fi
        done <<< "$FLAKEBOX_GIT_LS_TEXT"

        if [[ "''${#shellcheck_paths[@]}" -ne 0 ]]; then
          shellcheck --severity=warning "''${shellcheck_paths[@]}"
        fi
      '';
      toolchain.components = [
        "rustc"
        "cargo"
        "clippy"
        "rust-analyzer"
        "rust-src"
        "rustfmt"
      ];
    };
  };

  buildSrc = flakeboxLib.source.fromPaths {
    root = ./.;
    paths = [
      "Cargo.toml"
      "Cargo.lock"
      "crates"
    ];
  };

  multiBuild = (flakeboxLib.craneMultiBuild { }) (
    craneLib':
    let
      craneLib = craneLib'.overrideArgs {
        pname = projectName;
        src = buildSrc;
        # aws-lc-sys (via the fedimint client stack) builds with cmake;
        # some crates also discover native libs through pkg-config.
        nativeBuildInputs = [
          pkgs.cmake
          pkgs.pkg-config
        ];
        dontUseCmakeConfigure = true;
        env.RUSTDOCFLAGS = "-D warnings";
      };
    in
    rec {
      workspaceDeps = craneLib.buildWorkspaceDepsOnly { };

      workspace = craneLib.buildWorkspace {
        cargoArtifacts = workspaceDeps;
      };

      # Not --all-features: the lock file has Fedimint 0.12, and `fedimint-0-13` needs 0.13.
      clippy = craneLib.cargoClippy {
        cargoArtifacts = workspaceDeps;
        cargoClippyExtraArgs = "--all-targets --features fedi-stability-pool-client/cli -- --deny warnings";
        doInstallCargoArtifacts = false;
      };

      tests = craneLib.cargoTest {
        cargoArtifacts = workspace;
        cargoTestExtraArgs = "--features fedi-stability-pool-client/cli";
        doInstallCargoArtifacts = false;
      };

      cargoFmt = craneLib.cargoFmt { };
    }
  );

  treefmt =
    pkgs.runCommand "treefmt-check"
      {
        nativeBuildInputs = [
          pkgs.treefmt
          pkgs.nixfmt
          pkgs.rustfmt
          pkgs.taplo
        ];
        # CI keeps build output in the work tree between runs. Leave it out:
        # it holds generated code that is not formatted, and copying it into
        # the store takes longer than the check.
        src = pkgs.lib.cleanSourceWith {
          src = pkgs.lib.cleanSource ./.;
          filter =
            path: type:
            type != "directory"
            || !builtins.elem (baseNameOf path) [
              "target"
              "node_modules"
              ".nix-deps"
            ];
        };
      }
      ''
        cp -r $src work && chmod -R u+w work
        cd work
        treefmt --ci
        touch $out
      '';
in
{
  inherit sources;

  packages = {
    inherit treefmt;
    default = multiBuild.workspace;
  };

  ci = {
    inherit (multiBuild.ci)
      workspace
      clippy
      tests
      cargoFmt
      ;
  };

  legacyPackages = multiBuild;

  devShells = flakeboxLib.mkShells {
    packages = [
      pkgs.pkg-config
      pkgs.cargo-nextest
      # aws-lc-sys (via fedimint) builds with cmake
      pkgs.cmake
      pkgs.taplo
    ];
  };
}
