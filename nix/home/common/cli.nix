# CLI dev utilities shared across main systems, dev VMs, and devcontainers.
{ lib, pkgs, ... }:
let
  fishPlugins = with pkgs.fishPlugins; [
    # nixpkgs marks fzf-fish broken on Darwin due to checkPhase's `script` wrapper.
    (
      if pkgs.stdenv.hostPlatform.isDarwin then
        fzf-fish.overrideAttrs (old: {
          doCheck = false;
          meta = old.meta // {
            broken = false;
          };
        })
      else
        fzf-fish
    )
    colored-man-pages
    grc
    plugin-git
    fish-you-should-use
  ];
in
{
  home.stateVersion = "26.05";

  home.packages = with pkgs; [
    antigravity-cli
    bat
    bottom
    delta
    direnv
    eza
    fd
    fish
    fzf
    gh
    git
    grc
    helix
    jq
    jujutsu
    less
    neovim
    procs
    ripgrep
    rsync
    starship
    tldr
    wget
    zoxide
  ];

  # Load Nix-pinned fish plugins without enabling programs.fish (so config.fish stays an out-of-store symlink).
  xdg.configFile."fish/conf.d/10-nix-plugins.fish".text =
    lib.concatMapStringsSep "\n" (p: ''
      if test -d ${p}/share/fish/vendor_functions.d
        and not contains ${p}/share/fish/vendor_functions.d $fish_function_path
        set -p fish_function_path ${p}/share/fish/vendor_functions.d
      end
      if test -d ${p}/share/fish/vendor_completions.d
        and not contains ${p}/share/fish/vendor_completions.d $fish_complete_path
        set -p fish_complete_path ${p}/share/fish/vendor_completions.d
      end
      if test -d ${p}/share/fish/vendor_conf.d
        for f in ${p}/share/fish/vendor_conf.d/*.fish
          source $f
        end
      end
    '') fishPlugins
    + ''

      # plugin-git's vendor_conf.d/git.fish only runs __git.init if
      # $fisher_path/functions/__git.init.fish exists, which is false under Nix.
      if status is-interactive; and functions -q __git.init
        __git.init
      end
    '';
}
