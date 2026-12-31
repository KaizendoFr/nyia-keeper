# Connecting the Assistant to a Test Sidecar

The assistant can run your project's tests / console commands against a
docker-compose stack by reaching a locked-down **SSH sidecar** (an unprivileged
`runner` user with a forced-command allowlist). Nyia Keeper owns only *how the
assistant reaches the sidecar over the network* and that the key + ssh client survive
the mount/image. You provide the sidecar itself.

> No Docker socket is ever mounted. The basic path adds **no** extra capabilities.

## Key placement

Put the private key at `.nyiakeeper/cli-runner-access/id-runner` (mode `600`). The
mount/exclusion logic does **not** strip it — `id-runner` deliberately does not match
the secret patterns (`id_rsa`, `*.key`, `*.pem`, …). The `ssh` client is in the assistant image.

## Transport per mode

| Egress policy | Sidecar target | Notes |
| --- | --- | --- |
| `off` (default) | `127.0.0.1:2222` | Native Linux is host-networked, so the host loopback reaches the sidecar. |
| `restrict-local` | `host.docker.internal:2222` (host-gateway) | The container is on a bridge; reach the sidecar via host-gateway, and **add it to the allowlist** (see below). |

On Docker Desktop / WSL2 the container is already on a bridge in both modes, so use
`host.docker.internal:2222` (loopback `127.0.0.1` is the *container's* loopback there,
not the host's).

## Allowlist (restrict-local only)

Under `network_egress_policy=restrict-local` the LAN is denied by default — you must
allow the sidecar explicitly in `network-allow.conf` (see `docs/NETWORK_EGRESS.md`):

```
tcp sidecar 2222          # or:  tcp host.docker.internal 2222
```

A LAN database (e.g. mysql `3306`) left unlisted stays **blocked** —
the assistant reaches the sidecar but not the rest of your network.

## Verify it works

From inside the container, run a command the sidecar allows, then one it must refuse:

```bash
K=.nyiakeeper/cli-runner-access/id-runner
ssh -i "$K" -p 2222 runner@127.0.0.1 'vendor/bin/phpunit --version'   # an allowed command: it runs
ssh -i "$K" -p 2222 runner@127.0.0.1 'bash'                           # not on the allowlist: refused
```

Use the address of your mode from the table above.

## ⚠️ Limitation

With `network_egress_policy=off` (the default) on native Linux, the container is
host-networked and can reach your **entire LAN**, not just the sidecar. To bound it to
the internet + the allow-listed sidecar only, enable `restrict-local` (see
`docs/NETWORK_EGRESS.md`). That is the recommended setup when the assistant runs
against local infrastructure.

## See also

- `docs/NETWORK_EGRESS.md` — the egress policy + firewall + allowlist.
