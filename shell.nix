# DevShell entrypoint for stability-pool (`nix-shell`).
{
  shell ? "default",
  system ? builtins.currentSystem,
}:

(import ./default.nix { inherit system; }).devShells.${shell}
