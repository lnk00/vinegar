{
  description = "vinegar: a terminal file manager where a directory is a text buffer, in Odin";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      # The nixpkgs Odin is enough: vinegar needs no TLS, so it does not need
      # atui's dev-2026-12 pin. flake.lock follows the system's nixpkgs revision,
      # so the compiler is already in the store.
      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          packages = [
            pkgs.odin
            pkgs.ols
            pkgs.just
            # script(1), for tests/terminal.sh
            pkgs.util-linux
          ];
          # ols resolves core:/vendor: from ODIN_ROOT; point it at the same compiler.
          ODIN_ROOT = "${pkgs.odin}/share";
        };
      });

      formatter = forAllSystems (pkgs: pkgs.nixfmt);
    };
}
