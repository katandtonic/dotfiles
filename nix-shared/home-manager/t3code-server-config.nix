# Defaults and managed provider settings shared by NixOS and macOS fleet members.
{
  config,
  lib,
  pkgs,
  ...
}: let
  antigravityInstanceId = "antigravity";
  t3DataDirectory = config.services.t3code.dataDirectory or "${config.home.homeDirectory}/.t3";
  antigravityProfile = "${t3DataDirectory}/userdata/providers/antigravity/${builtins.hashString "sha256" antigravityInstanceId}";
  sharedSettings = builtins.fromJSON (builtins.readFile ../t3code-settings/defaults.json);
in {
  services.t3code = {
    # T3 disables account setup on managed provider instances. Use a shared
    # default so users can sign in while Nix supplies the usual agy binary.
    sharedSettings = lib.recursiveUpdate sharedSettings (lib.optionalAttrs
      (lib.meta.availableOn pkgs.stdenv.hostPlatform pkgs.antigravity-cli)
      {
        providerInstances.antigravity = {
          displayName = "Antigravity";
          enabled = true;
          config.binaryPath = "${pkgs.antigravity-cli}/bin/agy";
        };
      });
    settings = {
      providerInstances.claudeAgent = lib.mkDefault {
        driver = "claudeAgent";
        config.launchArgs = "--chrome";
        usageAccess = "allowed";
      };
    };
    keybindings = builtins.fromJSON (builtins.readFile ../t3code-keybindings.json);
    fleetManifest = import ../t3code-fleet.nix;
  };

  # T3 Code isolates Antigravity under its own GEMINI_HOME profile; mirror the
  # user's ~/.gemini skill directories there (replacing any empty directories
  # created on first launch).
  home.activation.linkT3CodeAntigravitySkills = lib.hm.dag.entryAfter ["writeBoundary"] ''
    gemini_home=${lib.escapeShellArg "${config.home.homeDirectory}/.gemini"}
    profile_dir=${lib.escapeShellArg antigravityProfile}

    for subdir in config/skills antigravity-cli/skills; do
      target="$gemini_home/$subdir"
      link="$profile_dir/$subdir"

      mkdir -p "$(dirname "$link")"
      if [ -L "$link" ]; then
        rm -f "$link"
      elif [ -d "$link" ]; then
        if ! rmdir "$link" 2>/dev/null; then
          echo "Skipping $link: non-empty directory exists" >&2
          continue
        fi
      elif [ -e "$link" ]; then
        echo "Skipping $link: non-directory entry exists" >&2
        continue
      fi

      ln -s "$target" "$link"
    done
  '';
}
