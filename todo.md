# To do on unmetered Wi-Fi

Written 2026-12-02 while the thinkpad was on a phone hotspot. Not committed.

## Switch both machines (downloads updated packages)

The last commits update home-manager to 27.05 and turn on the shared peer
caches. Switching downloads every package that changed.

```
nh os switch
update-pc
```

After switching, each machine uses the other's Nix cache. The thinkpad also
sends builds to the pc while the pc is idle. Both move store data over
Tailscale, so do this on unmetered Wi-Fi.

## Check the peer cache end to end

Already checked: the pc's cache serves narinfos signed with its `pc-peer-1`
key. Not yet checked: a full download verified against that key alone, and
the 127.0.0.1 forwarder under the real systemd socket. After switching:

```
journalctl -u 'nix-peer-cache-pc@*' --since -10min   # on the thinkpad
nix path-info --store http://127.0.0.1:5101 /run/current-system
```

## Think about metered networks

Peer caches and remote builds use mobile data when the thinkpad is on a
hotspot. Remote builds already require a direct, unrelayed path, but a hotspot
can still be direct. One option: skip remote builds, and maybe the peer cache,
while NetworkManager reports the connection as metered:

```
nmcli -t -f GENERAL.METERED dev show
```

## Clean up the hand-made Claude tunnels

These were superseded by cc-peer-tunnel. Auto mode wouldn't let Claude remove
them.

```
kill 140650 142558 125503
rm ~/.claude/sessions/31961.json ~/.claude/sessions/31961.*.key /run/user/1000/cc-socks/ts-31961.sock
```

## Prompt privacy

- The plaintext prompt is still fetchable on GitHub by commit hash (21cc45a,
  725c589). Ask GitHub support to purge those commits if that matters.
- The encrypted prompt is public for good, so its passphrase has to hold up
  against offline guessing. Consider a stronger one, set with
  `claude-prompt-edit`, then update ~/.config/claude-prompt/passphrase on both
  machines.

## Later

- Remove `stylix.enableReleaseChecks = false` in system/styling once
  Stylix's release.nix says 27.05.
