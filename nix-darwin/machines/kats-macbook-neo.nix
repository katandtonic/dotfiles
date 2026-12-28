{
  config,
  lib,
  pkgs,
  ...
}: let
  bwKat = pkgs.writeScriptBin "bw-kat" ''
    #!/bin/zsh -f
    set -eu
    setopt pipefail
    umask 077
    bw=${pkgs.bitwarden-cli}/bin/bw
    git_bin=${pkgs.git}/bin/git
    cache_dir="$HOME/.cache/bw-kat"
    mkdir -p "$cache_dir"
    chmod 700 "$cache_dir"
    unset BW_SESSION
    cache() {
      /usr/bin/env -i HOME="$HOME" PATH=/usr/bin:/bin "$git_bin" credential-cache \
        --socket="$cache_dir/session.sock" --timeout=43200 "$1"
    }
    lookup() {
      print -r -- $'protocol=bw-session\nhost=local\nusername=kat'
    }
    case "''${1:-status}" in
      login|unlock)
        if [[ "''${2:-}" != --check ]]; then
          key=$("$bw" "$@" --raw) || exit $?
          if [[ -z "$key" || "$key" == *[[:space:]]* ]]; then
            echo "No usable Bitwarden session returned." >&2
            exit 1
          fi
          domain="gui/$UID"
          service="$domain/local.kat.bw-session"
          /bin/launchctl bootout "$service" 2>/dev/null || true
          rm -f "$cache_dir/session.sock"
          /bin/launchctl bootstrap "$domain" "$HOME/.config/bw-kat/agent.plist"
          for attempt in {1..100}; do
            [[ -S "$cache_dir/session.sock" ]] && break
            sleep 0.05
          done
          [[ -S "$cache_dir/session.sock" ]] || { echo "Session cache failed to start." >&2; exit 1; }
          { lookup; print -r -- "password=$key"; print; } | cache store
          echo "Bitwarden session cached for 12 hours. Run bw-kat lock to end it early."
          exit 0
        fi ;;
      lock|logout)
        cache exit
        /bin/launchctl bootout "gui/$UID/local.kat.bw-session" 2>/dev/null || true
        exec "$bw" "$@" ;;
    esac
    entry=$({ lookup; print; } | cache get)
    if [[ "$entry" == *password=* ]]; then
      key=''${entry#*password=}
      export BW_SESSION=''${key%%$'\n'*}
    fi
    (( $# )) || set -- status
    exec "$bw" "$@" --nointeraction
  '';

  bitwardenAgentRules = ''
    # Passwords

    - Always use Kat's Bitwarden vault for passwords. Use `bw-kat` across projects. Check `bw-kat status` first and reuse the shared 12-hour session.
    - If locked, use `bw-kat unlock`. If signed out, use `bw-kat login` with Kat's confirmed vault host and account. Use a private secret prompt with file delivery and `--passwordfile` or let Kat unlock in Terminal. Never ask for secrets in chat or save the master password.
    - Match the site and account before using a credential. Filter search results to safe metadata locally. Pipe `bw-kat get password <item-id>` directly to the intended program's secure input. Never expose passwords, session keys, or full vault records in chat, logs, command arguments, or files.
    - If a matching entry is missing or ambiguous, ask Kat which entry to use. Do not fall back to other password stores. Leave the session available until it expires unless Kat asks to lock it with `bw-kat lock`.
  '';

  bitwardenAgentRulesFile = pkgs.writeText "kats-macbook-neo-bitwarden-rules.md" bitwardenAgentRules;
in {
  imports = [
    ../persistent-desktop.nix
    ../auto-upgrade.nix
    ../tailscale.nix
  ];

  myModules.tailscale.enrollment = "kat";

  nix.enable = false;
  nixpkgs.hostPlatform = "aarch64-darwin";
  networking.hostName = "kats-macbook-neo";
  system.primaryUser = "kat";
  system.stateVersion = 7;

  age.identityPaths = ["/etc/ssh/ssh_host_ed25519_key"];

  environment.etc."nix/nix.custom.conf".text =
    lib.concatStringsSep "\n" (lib.mapAttrsToList (
      name: value: "${
        if builtins.elem name ["substituters" "trusted-public-keys"]
        then "extra-${name}"
        else name
      } = ${
        if builtins.isList value
        then lib.concatStringsSep " " value
        else toString value
      }"
    ) (import ../nix-settings.nix))
    + "\n";
  environment.etc."nix/nix.custom.conf".knownSha256Hashes = [
    (builtins.hashString "sha256" config.environment.etc."nix/nix.custom.conf".text)
  ];

  users.users.kat.openssh.authorizedKeys.keys = (import ../../nix-shared/keys.nix).katKeys;

  programs.bash.enable = true;

  home-manager.users.kat = hm: let
    antigravityInstanceId = "antigravity";
    t3DataDirectory = hm.config.services.t3code.dataDirectory or "${hm.config.home.homeDirectory}/.t3";
    antigravityProfile = "${t3DataDirectory}/userdata/providers/antigravity/${builtins.hashString "sha256" antigravityInstanceId}";
  in {
    services.t3code.fleetManifest = lib.mkForce null;
    home.packages = [bwKat];
    home.sessionVariables.T3CODE_MANAGED_CONNECTIONS_FILE = "/Users/kat/.config/t3code/managed-connections.json";
    xdg.configFile."t3code/managed-connections.json".text = builtins.toJSON {
      version = 1;
      connections = [
        {
          environmentId = "fleet:kats-macbook-neo";
          label = "kats-macbook-neo";
          httpBaseUrl = "http://127.0.0.1:3774/";
          wsBaseUrl = "ws://127.0.0.1:3774/";
          token."$file" = config.age.secrets."t3code-managed-access-token.kats-macbook-neo".path;
        }
      ];
    };
    xdg.configFile."bw-kat/agent.plist" = {
      force = true;
      text = ''
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>Label</key><string>local.kat.bw-session</string>
          <key>ProgramArguments</key>
          <array>
            <string>${pkgs.git}/bin/git</string>
            <string>credential-cache--daemon</string>
            <string>/Users/kat/.cache/bw-kat/session.sock</string>
          </array>
          <key>Umask</key><integer>63</integer>
          <key>RunAtLoad</key><true/>
        </dict>
        </plist>
      '';
    };
    xdg.configFile."bw-kat/Sign-In.command" = {
      force = true;
      executable = true;
      text = ''
        #!/bin/zsh -f
        set -eu
        bw=${pkgs.bitwarden-cli}/bin/bw
        if ! "$bw" login --check >/dev/null 2>&1; then
          echo 'Use your Bitwarden account region or your own server.'
          read 'host?Vault host [bitwarden.com], bitwarden.eu, or full HTTPS URL: '
          case "$host" in
            ""|bitwarden.com|https://bitwarden.com|https://vault.bitwarden.com) host=https://bitwarden.com ;;
            bitwarden.eu|https://bitwarden.eu|vault.bitwarden.eu|https://vault.bitwarden.eu) host=https://vault.bitwarden.eu ;;
            https://*) ;;
            *) echo 'Expected an HTTPS server address.'; exit 1 ;;
          esac
          if [[ "$host" != "$("$bw" config server)" ]]; then
            "$bw" config server "$host"
          fi
          ${bwKat}/bin/bw-kat login
        else
          ${bwKat}/bin/bw-kat unlock
        fi
      '';
    };

    # Machine-local agent instructions for Bitwarden on kats-macbook-neo.
    home.file.".claude/rules/bitwarden.md" = {
      force = true;
      text = bitwardenAgentRules;
    };
    home.file.".gemini/config/rules/bitwarden.md" = {
      force = true;
      text = bitwardenAgentRules;
    };

    # Mirror ~/.gemini/config/rules into T3 Code's isolated Antigravity profile.
    home.activation.linkT3CodeAntigravityRules = hm.lib.hm.dag.entryAfter ["writeBoundary"] ''
      target=${lib.escapeShellArg "${hm.config.home.homeDirectory}/.gemini/config/rules"}
      link=${lib.escapeShellArg "${antigravityProfile}/config/rules"}
      mkdir -p "$(dirname "$link")"
      if [ -L "$link" ]; then
        rm -f "$link"
      elif [ -d "$link" ]; then
        if ! rmdir "$link" 2>/dev/null; then
          echo "Skipping $link: non-empty directory exists" >&2
          target=""
        fi
      elif [ -e "$link" ]; then
        echo "Skipping $link: non-directory entry exists" >&2
        target=""
      fi
      if [ -n "$target" ]; then
        ln -s "$target" "$link"
      fi
    '';

    # Keep ~/.codex/AGENTS.md writable (it lives in kat's codex-dotfiles repo)
    # while ensuring the Bitwarden section is present on this machine.
    home.activation.ensureCodexBitwardenRules = hm.lib.hm.dag.entryAfter ["writeBoundary"] ''
      codex_agents=${lib.escapeShellArg "${hm.config.home.homeDirectory}/.codex/AGENTS.md"}
      mkdir -p "$(dirname "$codex_agents")"
      if [ ! -f "$codex_agents" ]; then
        cp ${bitwardenAgentRulesFile} "$codex_agents"
        chmod 644 "$codex_agents"
      elif ! /usr/bin/grep -q '^# Passwords$' "$codex_agents"; then
        printf '\n' >> "$codex_agents"
        cat ${bitwardenAgentRulesFile} >> "$codex_agents"
      fi
    '';
  };
  launchd.user.envVariables.T3CODE_MANAGED_CONNECTIONS_FILE = "/Users/kat/.config/t3code/managed-connections.json";
}
