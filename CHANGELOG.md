# Changelog

Kept in the shape of [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), versioned by [semver](https://semver.org/spec/v2.0.0.html)

## [Unreleased]

### Added

- Import VMess, Shadowsocks, Hysteria v1, TUIC v5, and AnyTLS links. Hysteria links can specify a port list or range

### Fixed

- VLESS links retain the requested UDP packet format. HTTP Upgrade links retain the `Host` value, and WebSocket links can specify early data in the path
- The importer rejects unsupported TLS pins and TCP headers instead of discarding them
- Profile names with emoji or non-ASCII letters get distinct ASCII aliases. The same name gets the same alias in plain or percent-encoded form
- Read standard and URL-safe base64 subscriptions even if they omit padding or span several lines
- `skvpn sub sync` keeps distinct nodes with the same name in separate profiles. A change in subscription order no longer swaps those nodes
- For direct profiles, `skvpn ping` uses the network interface on the route to the test site. Proxy profiles keep their usual interface selection

## [3.2.0] - 2026-10-21

### Added

- `skvpn measure [--textfile PATH] [<name>…]` measures every profile without switching: TCP latency, time to the first byte and download speed of one bounded https file, and the round trip and loss of DNS queries over UDP. The downloads run one exit at a time. `--textfile` writes Prometheus metrics for node_exporter's textfile collector, replaced whole on every run, labelled by the profile name alone. `skvpn measure set <url>` picks the file. Needs `curl`
- `measure.enable`, `measure.interval` and `measure.textfile` on NixOS run it on a timer as a root oneshot with a memory cap and a time limit, counted from the end of the last run
- `skvpn top [--count N]` shows the speed through the running tunnel live, from sing-box's Clash API; `d` measures a download through the tunnel, and the screen says the monitor counts it too
- `monitor.enable` on NixOS opens that API on loopback behind a secret made once and kept in a root-only file. Off by default; turning it on or off restarts the running tunnel once
- skvpn's own [Tor](https://github.com/rokokol/skvpn/blob/v3.2.0/README.md#tor), with `tor.enable` on NixOS and `--tor` for the installer: `.onion` sites open from any program through the TUN, a SOCKS port serves programs set up for a proxy, and a profile switch never restarts it. It runs under a user of its own and reaches the network through bridges only
- `skvpn up tor [--via <name>]` sends everything that would go to a node through Tor, with Tor's own traffic direct or through the named node; `tor` is now a reserved profile name, so a share link or subscription entry called `tor` is skipped
- `skvpn tor bridges update [--country CC]` fetches bridges from the Tor Project's Moat service for the country of the preset the base routes direct, and reloads Tor; `skvpn tor` shows the unit, its bootstrap, its bridges and its SOCKS address
- `skvpn tor bridges add [<line>…]` and `skvpn tor bridges rm <address>…` keep bridges of your own, such as a bridge bot's lines, beside Moat's; an update replaces only Moat's
- `skvpn export --sfa --tor` gives the phone Orbot as the way to `.onion` sites and as one more exit; the exit is not proven yet, see the README's phone section
- `ping`, `measure` and `export --sfa` with no names leave the `tor` profile out
- a [hold](https://github.com/rokokol/skvpn/blob/v3.2.0/README.md#hold) between two sing-box processes: `skvpn up`, `restart` and a `down` to the guard refuse this host's outgoing traffic until the new sing-box is ready, and a sing-box that fails does the same until its restart is up. If nothing comes up, `skvpn down --no-guard` lets the network go. A new `skvpn-nft@.service` runs the hold for the CLI

### Changed

- the DNS-over-TLS server behind the tunnel defaults to Cloudflare's `1.1.1.1` instead of Google's `8.8.8.8`, on NixOS (`dns.remoteServer`) and for the installer (`--dns-server`). Google forwards a part of the client address to the sites it resolves, and Cloudflare does not. A host that sets the server keeps it

### Fixed

- a profile that `skvpn up` could not start is stopped before the guard starts, so `Restart=on-failure` no longer tries it again every ten seconds beside the guard
- `skvpn down` also stops a profile that waits for its automatic restart, which systemd does not count as active

## [3.1.0] - 2026-10-04

### Added

- `direct.bittorrent.enable` on NixOS and `--direct-bittorrent` for the installer route BitTorrent around the tunnel: the common clients `policy.json` lists join the split names whole, each also under the `.NAME-wrapped` name a Nix wrapper runs as, and traffic the sniffer recognises as BitTorrent leaves direct whatever the process. Off by default

### Fixed

- a phone on `skvpn export --sfa` resolves short tailnet names such as `se-1`, as a host with Tailscale does: the tailnet's DNS server expands them by its search domains, and it takes every name it claims rather than only those under `.ts.net`

## [3.0.0] - 2026-10-03

### Added

- a guard for the off state: with `guard.ai.enable`, `guard.zones` or `guard.geosite` on NixOS, or `--guard-ai`, `--guard-zone` and `--guard-geosite` for the installer, `skvpn down` starts a sing-box on the same base that sends everything direct but refuses the listed sites, by name lookup and by connection; boot starts it when there is no profile to restore, `skvpn up` stops it, `skvpn status` reports it and `skvpn restart` restarts it. The AI preset is the `geosite-category-ai-!cn` rule-set, pinned in the flake's lock like the country presets
- `syncthing.enable`, following `services.syncthing.enable`, and the installer's `--syncthing` keep Syncthing's QUIC on the port its peers know
- the distro suite runs the bypass script as the service user and proves the guard on the distribution's own sing-box: a guarded zone neither resolves nor connects by its TLS name, while an unlisted site does
- `skvpn export [<name>]` prints the config a profile runs with on this host, merged by sing-box itself
- `skvpn export --sfa` prints a whole config for sing-box for Android: every profile in one group the app switches on the fly, the host's direct policy with its rule-sets fetched by URL, the LAN kept outside the tunnel, the tailnet through the app's own Tailscale endpoint when the host runs Tailscale (`--no-tailscale` leaves it out), and the host's guard as a Direct mode that keeps refusing the guarded sites
- `skvpn down --no-guard` leaves everything off, the guard included

### Changed

- **the installer needs `nftables`**: every install now runs the bypass rules below, so `install.sh` refuses to go on without `nft`, and its preflight prints how to get it on each distribution. Re-running an older install on a host without nftables stops at the preflight

### Fixed

- a UDP service on the host answers peers on the internet while a profile is up: sing-box sent the answers into the TUN and out from a new port, which broke Syncthing's QUIC and inbound Tailscale ([WORKAROUNDS.md](https://github.com/rokokol/skvpn/blob/v3.0.0/WORKAROUNDS.md))
- with `tailscale.enable` or `--tailscale`, tailscaled's own peer traffic stays off the tunnel, and two tailnet hosts behind one network reach each other directly instead of through the exit node ([WORKAROUNDS.md](https://github.com/rokokol/skvpn/blob/v3.0.0/WORKAROUNDS.md))
- the installer's `--docker` now bypasses dynamically named `br-*` bridges too, as the NixOS module already did
- the `extraSettings` description said a later file replaces a scalar; sing-box keeps the first one, so a scalar the base sets cannot be changed there ([PITFALLS.md](https://github.com/rokokol/skvpn/blob/v3.0.0/PITFALLS.md))

## [2.0.0] - 2026-09-15

### Added

- `skvpn ping [<name>…]` measures latency to a site through every profile — or the named ones — without switching: one throwaway sing-box with no inbounds carries every profile as an outbound and answers a Clash-API URL test for each, binding to the physical interface with the mark the active TUN's `auto_redirect` lets out, so the numbers are never taken inside the active tunnel; `skvpn ping set <host|url>` picks the site (https only — sing-box's test swaps a plain-http site for its own without a word; default `https://www.google.com/generate_204`), `skvpn status --ping` appends the table, and `SKVPN_SING_BOX` names the binary when it is not on `PATH`
- split tunnelling, bypass only: the NixOS options `split.names`, `split.paths` and `split.ips` and the installer's repeatable `--split [name|path|ip] VALUE` render process-name, executable-path and CIDR rules routed `direct` into the base (with the process kinds resolving through the local bootstrap too); names and paths take `*`/`?` wildcards, rendered as a `process_path_regex` since sing-box's exact fields take none; `skvpn split add|rm` keeps an imperative list beside them in `base.d/70-split.json` and asks for a `skvpn restart` rather than dropping the tunnel on its own, and `skvpn split ls` shows both lists — `path` stands in for a PID, which sing-box cannot match; a fourth kind, `domain`, takes a site as a bare name, a URL or `*.example.com` and is the same `domain_suffix` rule as `direct.zones` / `--direct-zone`, matched on the name asked for rather than an address; an IDN is stored as DNS carries it and listed as a person reads it, `пример.рф (xn--e1afmkfd.xn--p1ai)`
- the distro suite now proves split tunnelling and ping on the distribution's own sing-box: with the blocking TUN up, `curl` (declared by name) and `python3` (added by path wildcard) reach out directly while an unlisted process gets no answer, and `skvpn ping` reports milliseconds for a direct profile — which only happens when the probe's mark takes its sockets out of the tunnel
- `skvpn restart`: start the active profile over on the base as it is now, which is how a changed split list — or any other `base.d` edit — gets onto the wire
- `skvpn boot <name>` pins a profile for boot regardless of what is up, `skvpn boot last` goes back to following the last `up`, and a bare `skvpn boot` shows the choice; `restore` starts the pin first, and a pinned profile that is deleted or pruned drops its pin

### Fixed

- the base turns on `dns.reverse_mapping`: a connection that carries no name of its own — a Minecraft server, any binary protocol the sniffer cannot read — used to miss every domain rule and go through the tunnel, because only HTTP and TLS ever had a name to match; now the name the client resolved is handed back to its connection. Found live: a game server listed as a split domain stayed inside the tunnel while listing the game's process worked
- the NixOS unit now grants `CAP_SYS_PTRACE` and `CAP_DAC_READ_SEARCH` like upstream's template unit does: matching a connection to a process reads other users' `/proc/<pid>/fd` and `exe`, and without them every process rule was a silent no-op — the installer's drop-in adds the same two for a distribution whose unit trims them, and the distro suite now runs its fixture sing-box as the service user with the unit's capabilities instead of root, so this cannot pass by accident again

### Removed

- the `--uninstall` fallback for installs made before the manifest existed (skvpn < 1.1), which guessed a fixed file list: an install with a binary but no manifest is now named and left alone, with a pointer at the old version's uninstaller — checked before any unit is stopped or sysctl restored, and a second `--uninstall` after a clean one stays quiet

### Changed

- DNS rules are written in sing-box's action form, `action: route` with the server, rather than the bare `server` field deprecated in 1.11 — the same rules, in the shape the current documentation gives them
- **`skvpn ls` no longer prints the nodes' addresses by default** — a node's address is part of what the profile keeps private, and a pasted table should not carry it; `--servers` adds the column, on `ls`, `ping` and `status --ping` alike
- `skvpn status` shows the `on boot` line only while the restore unit is enabled — with `restore.enable = false` or an install made with `--no-restore` the choice is kept but not what boot does — and spells out `(last up)` when the line is following `up` rather than a pin
- **a re-install keeps the tunnel up**: the installer restarts each active `sing-box@<profile>` by name instead of a glob `try-restart`, watches it stay active for `RESTART_SETTLE_TICKS` half-seconds, and on failure puts the previous `base.d` files and drop-in back, restarts the instance onto them, prints the unit's journal and exits nonzero — the boot choice and profiles are never touched
- `install.sh` now exits 2, not 1, on a usage error — an unknown flag, a relative `--prefix`/`--destdir`/`SYSCONFDIR`/`LOCALSTATEDIR`/`SYSTEMD_UNITDIR`, a value flag given no value, or `--uninstall` combined with a configuration flag — and `--help` ends with the `Exit` sentence naming every code it can produce; a missing dependency in the preflight still exits 1
- `install.sh`'s completions are now drift-checked against it by the vendored [bash-best-practices](https://github.com/rokokol/bash-best-practices-skill) `check-sh.sh -c`, replacing `tests/check-completions.sh`

## [1.1.0] - 2026-08-31

### Added

- NixOS Docker routing now follows the configured default bridge and address pools, and bypasses dynamically named `br-*` interfaces in nftables instead of excluding only `docker0`
- a complete non-NixOS systemd installation with base config, an `ExecStart` drop-in for the package's template unit, boot restore and subscription timer; installer flags for the NixOS routing, Tailscale, TUN, DNS, extra settings and trusted-user options; idempotent `--fix-discord-voice` and `--uninstall`
- dependency preflight with installation guidance for Arch, CachyOS, Debian, Ubuntu and Fedora — every runnable step printed as a `$ command` line, and the distro suite runs exactly those lines, so the guidance cannot rot unnoticed
- `docker.enable` and the matching installer flag `--docker`: keep Docker bridge traffic out of the TUN, following `virtualisation.docker.enable` by default the way the Tailscale exclusion follows its service
- a `VERSION` file as the one place the version lives: `nix/package.nix` reads it, `skvpn --version`/`-v` and `./install.sh --version`/`-v` print it, and CI refuses a release whose `CHANGELOG.md` has no heading for it
- `--uninstall` by manifest: the install writes `share/skvpn/install-manifest` naming every file it created, and uninstall consumes it — installs made before the manifest are still removed by the old fixed list for one release
- `--no-systemd`: a real install that skips every live `systemctl` and `sysctl` call, for containers and image builds without PID 1 systemd
- tab completion for `install.sh` itself (`source completions/install.sh.bash` or `.zsh`), with a drift check that fails the lint when a flag exists in only one of the three places
- distro tests: `tests/distro.sh` installs for real, as root, in `debian`/`ubuntu`/`archlinux`/`fedora` `:latest` containers by running the preflight's own printed guidance, proves a nested Docker daemon can download from Ubuntu repositories through the active TUN, then exercises the CLI and uninstalls by the manifest; CI runs them on every push to master and weekly, never on pull requests, with one README badge per distribution
- `tun.stack` and `--stack`: choose the TUN's TCP/IP stack, retaining `system` as the default
- `tun.ipv6` and `--no-ipv6`: drop the TUN's v6 address on a host with no IPv6 upstream, where `auto_route` otherwise installs a v6 default route to nowhere and whatever reaches for v6 first waits on it

### Changed

- **the installer is declarative**: each run converges the system to exactly the flags given, so a run without `--fix-discord-voice` now removes the fix and restores the saved reverse-path filter value — `--no-fix-discord-voice` is gone, its behavior is the default
- the shell lint's file list lives only in the flake's `scripts-lint` check; the CI shell job builds that check instead of repeating the commands

## [1.0.0] - 2026-08-29

Split out of [rokokol/huix](https://github.com/rokokol/huix), where it was a script and a service module in the NixOS configuration

### Added

- `skvpn sub|add|rm|ls|up|down|restore|status`: sing-box profiles from share links or a subscription, switched as `sing-box@<name>` systemd template instances
- bash and zsh completions; profile names complete live via `skvpn ls --names`, which needs no root because the profiles directory lists for everyone while the files stay `0640`
- `trustedUsers`: a NOPASSWD sudo rule plus a `skvpn = "sudo skvpn"` alias, so listed users type neither sudo nor a password
- `nixosModules.default` carrying the whole mechanism — the template unit, boot restore (optional via `restore.enable`), daily subscription sync, the service user — and a generic base config: TUN, DNS with a local bootstrap, a Tailscale exclusion toggle, direct zones and local rule-sets as policy knobs, `extraSettings` merged by sing-box's own `-C` semantics
- country presets `direct.russia.enable` / `direct.china.enable` / `direct.iran.enable`: the domestic zone suffixes (IDN ccTLDs included) plus the matching geosite/geoip rule-sets, pinned in this flake's own lock and refreshed by the weekly lock bump
- credential hygiene: profile files and the subscription URL are created with their final mode already tight, the sync stamp carries no URL, and a subscription entry can never overwrite a profile added by hand
- `overlays.default`, `install.sh` for systems without Nix
- checks: the suite against a scratch `SKVPN_ROOT` with a stubbed `systemctl` and a `file://` subscription, golden files for the three link parsers, module wiring against stubs and against the real nixpkgs module set, shell lint
