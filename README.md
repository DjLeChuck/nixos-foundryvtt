# nixos-foundryvtt

A NixOS module to run one or more [FoundryVTT](https://foundryvtt.com/) instances
(e.g. one per major version) as hardened systemd services.

## Usage

Add this flake as an input and import `nixosModules.default`:

```nix
{
  inputs.foundryvtt.url = "github:DjLeChuck/nixos-foundryvtt";

  outputs = { self, nixpkgs, foundryvtt, ... }: {
    nixosConfigurations.myhost = nixpkgs.lib.nixosSystem {
      modules = [
        foundryvtt.nixosModules.default
        {
          services.foundryvtt-instances.v14.port = 30014;
        }
      ];
    };
  };
}
```

Each attribute under `services.foundryvtt-instances` is an independent instance,
run as its own `foundryvtt-<name>.service`.

## Getting a FoundryVTT release onto the machine

FoundryVTT is proprietary software and cannot be redistributed, so this module
does not (and cannot) fetch or package it. For each instance:

1. Download the `NodeJS` release zip for the version you want from your
   FoundryVTT account.
2. Copy it to `/var/lib/foundryvtt/archives/<name>.zip` (matching the
   attribute name you used, e.g. `v14.zip`). That directory is created by the
   module independently of any instance's state, so you can drop files there
   any time, including before the first boot.

## Giving your own user free rein over the data

Add your own user to the `foundryvtt` group:

```nix
users.users.<you>.extraGroups = [ "foundryvtt" ];
```

The archives directory and each instance's `data`/`app` directories are
`2770` (group read/write/execute + setgid) and owned by `foundryvtt:foundryvtt`,
and the service itself runs with `UMask = "0007"`. The setgid bit means any
file or directory created in there — by the service _or_ by you — keeps the
`foundryvtt` group and stays group-writable. Once you're in that group you
can browse, edit, or delete anything under `/var/lib/foundryvtt/` with no
`sudo`, exactly as if it were your own — no permission dance required.

This is a deliberate trade-off: it's more permissive than a typical
service-isolation setup, in exchange for being able to poke around your own
campaign data freely. It does **not** mean the FoundryVTT process itself
gains any of your privileges — it still runs as the dedicated `foundryvtt`
system user, not your account, so it never inherits your group
memberships or touches your home directory (blocked by `ProtectHome`).
Only the reverse direction (you → its files) is opened up.

The service unpacks the archive into its state directory once (on first
start, or after you delete `main.js` from it to force a re-unpack) — it does
not detect in place that you've replaced the archive with a newer version.
To upgrade an instance in place, stop the service, remove its app directory
contents, replace the archive, and start it again.

## GNOME Shell extension (optional)

If your GNOME desktop runs on the **same machine** as the FoundryVTT services
(e.g. a home server you also sit at), you can enable a top-bar extension that
shows each instance's status (running / crashed / stopped) and lets you
start/stop them with a click, with no `sudo`/password prompt for members of a
dedicated group:

```nix
services.foundryvtt-gnome-extension.enable = true;
users.users.<you>.extraGroups = [ "foundryvtt-control" ];
```

The extension talks to systemd over the local system D-Bus only — it has no
network component and cannot control instances running on a different
machine. It discovers instances by pattern-matching `foundryvtt-*.service`
units directly via systemd, so it stays in sync automatically as you add or
remove instances; no extension configuration is needed.

| Option         | Default                | Description                                                                                        |
| -------------- | ---------------------- | -------------------------------------------------------------------------------------------------- |
| `enable`       | `false`                | Installs the extension, its polkit rule, and enables it by default (via dconf) for GNOME sessions. |
| `controlGroup` | `"foundryvtt-control"` | Group allowed to start/stop/restart `foundryvtt-*.service` units without a password.               |

Being enabled by default via dconf doesn't lock it on — you can still turn it
off per-session from GNOME's Extensions app, matching its "optional" nature.

The panel icon (`gnome-extension/icons/fvtt-d20.png`) comes from Foundry
Gaming, LLC's Community Content Kit, which is meant to be shared/reused by
the community — unlike the FoundryVTT application archive itself, which this
repo never fetches or ships (see above).

## Options

| Option         | Default                                   | Description                                                                                        |
| -------------- | ----------------------------------------- | -------------------------------------------------------------------------------------------------- |
| `enable`       | `true`                                    | Whether to create this instance. Does not control auto-start — see `autoStart`.                    |
| `user`         | `"foundryvtt"`                            | System user the service runs as. Must already exist if overridden.                                 |
| `group`        | `"foundryvtt"`                            | System group the service runs as. Must already exist if overridden.                                |
| `port`         | _(required)_                              | TCP port the instance listens on.                                                                  |
| `openFirewall` | `false`                                   | Opens `port` in the firewall. Off by default — enable explicitly per instance.                     |
| `autoStart`    | `false`                                   | Starts the service at boot. Off by default — enable explicitly per instance to auto-start at boot. |
| `archive`      | `/var/lib/foundryvtt/archives/<name>.zip` | Path to the manually downloaded release zip.                                                       |
| `readWritePaths` | `[ ]` | Extra paths the service may write to despite `ProtectSystem=strict`. Unix permissions are not touched. |
| `nodePackage`  | `pkgs.nodejs`                             | Node.js used to run this instance; override for versions needing an older Node.                    |

`readWritePaths` only lifts the sandbox's read-only restriction. The service
user (`foundryvtt` by default) still needs Unix write access to those paths —
e.g. via a `systemd.tmpfiles.rules` ACL entry such as
`A+ /path - - - - u:foundryvtt:rwX,d:u:foundryvtt:rwX` in your own config.

Declaring an instance does **not** start it automatically: the service unit is
created, but by default nothing launches it. Either set
`services.foundryvtt-instances.<name>.autoStart = true;` so it starts at boot, or
start it manually after placing the archive:

```console
systemctl start foundryvtt-<name>.service
```

Data and unpacked app files live under `/var/lib/foundryvtt/<name>/{data,app}`,
managed automatically via systemd's `StateDirectory=` (created with the right
ownership before the service starts — no manual `mkdir`/`chown` needed).

## Security model

By default, all instances run as a single dedicated system user/group
(`foundryvtt`), not as your desktop/login user. Override `user`/`group`
per instance if you want stronger isolation between versions (you're
responsible for declaring those accounts yourself).

Each service also runs under a fairly complete systemd sandboxing profile
(`ProtectSystem=strict`, `ProtectHome`, namespace/kernel/clock protections,
a restricted `SystemCallFilter`, empty capability sets, etc.) — the same
checklist `systemd-analyze security` scores against.

One notable hardening option is **deliberately not set**: `MemoryDenyWriteExecute`.
Node's V8 engine needs pages that are both writable and executable for its
JIT compiler; enabling this option breaks Node at runtime. If you're auditing
this module's hardening and are tempted to add it back, don't.

Enabling `services.foundryvtt-gnome-extension` deliberately widens what an
unprivileged local user can do without `sudo`: members of `controlGroup`
(`foundryvtt-control` by default) can start/stop/restart systemd units, via a
polkit rule. That grant is scoped as narrowly as polkit allows — only unit
names matching `foundryvtt-*.service`, only the `start`/`stop`/`restart`
verbs — never blanket `org.freedesktop.systemd1.manage-units` control over
arbitrary units. It's unrelated to, and not implied by, membership in the
file-access `foundryvtt` group.

## Testing

`nix flake check` runs three checks:

- `eval` — builds a minimal container-style NixOS system using the module,
  catching option/type/assertion errors cheaply.
- `vmTest` — boots a real VM with a fake app archive and verifies the
  hardened systemd service actually starts, serves HTTP traffic, and can
  write to its state directory.
- `polkitTest` — verifies the polkit rule behind the optional GNOME
  extension: a `foundryvtt-control` member can start/stop a
  `foundryvtt-*.service` unit without a password, a non-member is denied,
  and root is unaffected.

What's **not** covered by `nix flake check`, since GNOME Shell can't be
driven headlessly, and must be checked manually on a real GNOME session after
enabling `services.foundryvtt-gnome-extension`:

- The extension actually loads and shows up in the top bar / Extensions app.
- The dropdown lists the right instances with the right status, updating live.
- Clicking Start/Stop works with no polkit password prompt for a
  `foundryvtt-control` member.
