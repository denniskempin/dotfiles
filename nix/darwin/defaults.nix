# Only keys that were actually set on this Mac on 6 Oct 2026.
# Unset keys stay unset. 557 preference domains exist; this is the allowlist.
let
  # Sparkle reads these from the app's defaults domain. Keep checks and
  # automatic updates enabled on trusted host apps.
  sparkleOn = {
    SUEnableAutomaticChecks = true;
    SUAutomaticallyUpdate = true;
  };
in
{
  networking.applicationFirewall = {
    enable = true;
    enableStealthMode = true;
    blockAllIncoming = false;
  };

  system.defaults = {
    NSGlobalDomain = {
      AppleInterfaceStyle = "Dark";
      NSAutomaticSpellingCorrectionEnabled = true;
    };

    dock = {
      autohide = true;
      tilesize = 48;
      # Spaces stay in creation order.
      mru-spaces = false;
    };

    finder = {
      FXPreferredViewStyle = "Nlsv";
      ShowStatusBar = false;
    };

    # "Displays have separate Spaces" on. OmniWM will not manage windows
    # without it. Changing it takes a logout.
    spaces.spans-displays = false;

    trackpad.Clicking = false;

    # Ghostty enables Sparkle in its own config (auto-update = download).
    # CustomUserPreferences writes per-key via `defaults write`, avoiding
    # Home Manager's `targets.darwin.defaults` (`defaults import`) which
    # clobbers unrelated preferences in these domains.
    CustomUserPreferences = {
      "dev.orbstack.OrbStack" = sparkleOn;
      "org.hammerspoon.Hammerspoon" = sparkleOn;
      "org.pqrs.Karabiner-Elements.Settings" = sparkleOn;
    };
  };

  # Login items have no nix-darwin option. Recorded so a later reconcile can
  # see them: Hammerspoon, Raycast, Gemini, Todoist, and OmniWM (its Start at
  # Login switch, which settings.toml does not hold).
  #
  # ~/Library/LaunchAgents/com.google.GoogleUpdater.wake.plist belongs to
  # Chrome, which rewrites it on update.
}
