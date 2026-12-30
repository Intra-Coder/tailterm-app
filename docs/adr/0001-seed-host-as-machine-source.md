# Seed as the source of the Machine list

Status: accepted

The app has no way to read the owner's tailnet from the phone without an extra credential or an embedded node. It learns the Machine list by running `tailscale status --json` over a credential-free Session on the first answering Seed (default order: acorn, pine, elm), caches the list on the phone, and pins each Machine's SSH host keys from its `sshHostKeys` field.

## Considered Options

- **Official Tailscale Android app as a data source.** Rejected: its manifest declares only the CONNECT_VPN, DISCONNECT_VPN and USE_EXIT_NODE intents, handled by IPNReceiver and AutomationActivity. It has no content provider, AIDL service or LocalAPI socket that exposes peer data. Source: https://github.com/tailscale/tailscale-android/blob/main/android/src/main/AndroidManifest.xml
- **Tailscale REST API `GET /api/v2/tailnet/-/devices`** (its response includes `sshEnabled`). Rejected: it needs an API access token, which expires after 1 to 90 days, or an OAuth client secret, both stored on the phone. That is an extra credential the owner explicitly did not want. The endpoint also exposes no host keys. Source: https://tailscale.com/docs/reference/tailscale-api.md
- **Embedding tsnet / libtailscale.** Rejected: the app would become a second tailnet device with its own login, the build would be a large gomobile build, and an Android bug is open (tailscale/tailscale#17311).
- **MagicDNS.** Rejected: it resolves names that are already known but cannot list them.

## Consequences

- At least one Seed with Tailscale SSH enabled must be reachable. If none answers, the cached list is the only source.
- A Seed sees only the Machines the tailnet policy lets it see, so the list depends on which Seed answers.
- The fields come from the `Status` and `PeerStatus` types in https://github.com/tailscale/tailscale/blob/main/ipn/ipnstate/ipnstate.go. `status --json` is not a documented stable API, so its shape may change between Tailscale releases.
- The cached list keeps working offline. Connecting still requires the tailnet to be reachable.
- Host-key pinning comes from the same response, so it needs no extra request. Checked on 2026-12-09: from a Linux Seed, every SSH-enabled peer, tagged ones included, carries its host keys, even though the policy denies Seed-to-peer SSH logins.
- The Seed's own entry (`Self`) carries no `sshHostKeys`, so a Seed cannot be checked against its own response. A Seed's host key is therefore trusted silently on first contact, remembered on the phone, and enforced on every later Seed query and Session, the Session to the answering Seed (listed as a Machine) included. The keys an answering Seed publishes for each listed Machine are remembered too, replacing whatever was remembered for it, a Seed's first-contact key included; so another Seed asked later is verified against its published keys rather than trusted on first contact. A Seed whose key no longer matches is not used: its answer is discarded, discovery moves to the next Seed, and the owner is warned.
- Every presented host key is verified, re-exchanges included, before any login, against the published keys or, failing those, the remembered ones. A mismatch refuses the Session with a HostKeyMismatch and no option to continue. Only a Machine with neither, such as an address typed by hand, still asks the owner to confirm the fingerprint.
- Remembered keys are public host keys only, kept per Machine name in the app's own DataStore file, which is excluded from backup.
- A Machine is named by the first label of its MagicDNS name (`DNSName`), not by the OS hostname (`HostName`), which can differ (for example `spruce` versus `violet`).
