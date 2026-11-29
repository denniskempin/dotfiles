# Security model for personal software development

The goal is to treat development environments as low trust environments to protect sensitive information on my main workstation / MacBook.

## Overview

I use 3 machines:

- A MacBook Pro, which holds my personal information and is highly trusted.
- A local dev VM in OrbStack, for local development, low trust.
- A remote dev VM in a fly.io sprite, for mobile friendly development, low trust.

## MacBook - Highly Trusted

Managed via [nix-darwin](../nix/darwin/default.nix). Installed applications have to be highly trusted,
either through nix, Mac App Store or manually from a trusted source.

These highly trusted applications should auto-update to ensure prompt fixes to zero day exploits.

- No local dev tools
- No auth tokens on disk
- SSH key and auth tokens stored in 1password

## dev-local VM

Runs on OrbStack, home managed by [nix](../nix/home/dev-local.nix). SSH auth forwarding gives access to
everything important but is protected on the host via 1password with Touch ID.

- `--isolated` OrbStack VM to prevent host access
- All dev tools installed via nix
   - Pinned in flake.lock
   - Lock is updated with a 2 week delay to allow possible supply chain issues to be discovered in public.
- No local auth tokens
- Only authentication comes through SSH auth forwarding

## dev-remote VM

Runs on fly.io sprites, home managed by [nix](../nix/home/dev-remote.nix). Limited github access, cannot push anything to main ever.

- No SSH auth forwarding, since used via mobile devices.
- Github access through [Sprite Connector](https://docs.fly.io/sprites/concepts/connectors)
  - Personal Access Token limited to select repos (excluding dotfiles), no permission to create or submit PRs.
  - All repos have RuleSets for main branch protection.
- Otherwise identical to dev-local
