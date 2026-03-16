{
  description = "Ruby DSL for PostgreSQL Row Level Security policies";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs = { self, nixpkgs }:
    let
      systems = [ "x86_64-linux" "aarch64-linux" "aarch64-darwin" ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f {
        pkgs = nixpkgs.legacyPackages.${system};
      });
    in
    {
      devShells = forAllSystems ({ pkgs }: {
        default = pkgs.mkShell {
          buildInputs = with pkgs; [
            ruby_3_3
            sqlite
            pkg-config
            libyaml
            zlib
          ];

          shellHook = ''
            export GEM_HOME="$PWD/.gems"
            export PATH="$GEM_HOME/bin:$PATH"
          '';
        };
      });

      packages = forAllSystems ({ pkgs }:
        let
          ruby = pkgs.ruby_3_3;

          gems = pkgs.bundlerEnv {
            name = "rls-dsl-gems";
            inherit ruby;
            gemdir = ./.;
            buildInputs = with pkgs; [ sqlite ];
          };

          src = pkgs.lib.sourceByRegex ./. [ ".*\\.rb$" ];
        in
        {
          default = pkgs.writeShellScriptBin "test-rls" ''
            exec ${gems}/bin/bundle exec ${ruby}/bin/ruby ${src}/test_rls.rb
          '';
        });

      checks = forAllSystems ({ pkgs }: {
        test = pkgs.stdenv.mkDerivation {
          name = "rls-dsl-test";
          src = self;

          nativeBuildInputs = [
            self.packages.${pkgs.system}.default
          ];

          buildPhase = ''
            test-rls > output.txt 2>&1
            grep -q "CREATE POLICY" output.txt
            grep -q "jobs_admin_select" output.txt
            grep -q "jobs_engineer_select" output.txt
            grep -q "job_assignments" output.txt
            grep -q "request.jwt.claims" output.txt
          '';

          installPhase = ''
            mkdir -p $out
            cp output.txt $out/
          '';
        };
      });
    };
}
