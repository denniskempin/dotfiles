# Sorts ahead of the Nix-managed plugins in conf.d, which check for grc, tldr and
# friends when they load. Nix profiles go ahead of Homebrew and distro
# packages. Homebrew fish does not read the /etc/fish config nix-darwin writes,
# so nothing else adds these. Missing directories are skipped.
set -l user_name "$USER"
test -n "$user_name"; or set user_name (id -un)

if not set -q IN_NIX_SHELL; and not string match -q '/nix/store/*' -- $PATH[1]
    fish_add_path -P -m /opt/homebrew/bin /opt/homebrew/sbin
    fish_add_path -P -m ~/.nix-profile/bin /etc/profiles/per-user/$user_name/bin /run/current-system/sw/bin /nix/var/nix/profiles/default/bin
else
    fish_add_path -P -a ~/.nix-profile/bin /etc/profiles/per-user/$user_name/bin /run/current-system/sw/bin /nix/var/nix/profiles/default/bin /opt/homebrew/bin /opt/homebrew/sbin
end
