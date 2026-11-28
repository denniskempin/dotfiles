# CLI dev utilities shared across main systems, dev VMs, and devcontainers.
{ config, pkgs, ... }:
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

  programs.fish = {
    enable = true;
    generateCompletions = false;
    plugins = map (p: {
      name = p.pname;
      inherit (p) src;
    }) fishPlugins;
    shellInit = ''
      source ${config.home.homeDirectory}/dotfiles/configs/fish/config.fish
    '';
    # plugin-git's conf.d/git.fish only runs __git.init if
    # $fisher_path/functions/__git.init.fish exists, which is false under Nix.
    interactiveShellInit = ''
      if functions -q __git.init
        __git.init
      end
    '';
  };
}
