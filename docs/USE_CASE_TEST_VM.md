# Use case: an assistant that runs its own test environment

The assistant writes code, sends it to a virtual machine (VM), runs it there, reads the logs and fixes what is
broken. You do not have to copy or restart anything for it. The VM is a place where it cannot hurt your
computer.

The skill `/nyia-test-vm` helps with the first step: it gives the assistant two templates, a `Vagrantfile`
and a `provision.sh`, with safe defaults. The assistant adapts them to your project and tells you what
differs from the defaults. It is a helper, not a gate. The templates are a base, and you can ask for anything
in the VM's setup.

## What was tested

| # | What | Status |
|---|---|---|
| A0 | The templates: syntax (`bash -n`, `shellcheck`), each default present, the helper's verbs | tested (BATS, `tests/bats/test_test_vm_skill.bats`) |
| A1 | The firewall rules the script generates | the exact rule set is compared in BATS, and loaded in a scratch network namespace when `nft` exists (skipped otherwise). A manual namespace check on an earlier version of the rules left no transcript; it counts as nothing until the real run (A2) |
| A2 | A real `vagrant up`, with the checks of the run sequence | done once, 2026-12-25: libvirt (`vagrant-libvirt` 0.12.2, Vagrant 2.4.9), box `alvistack/ubuntu-24.04` 20260108.1.1, on Ubuntu 26.04. That computer was itself a VM. The run found three defects in `provision.sh`; they are fixed, and the checks pass on a new VM and after a reboot |
| A3 | macOS | not yet |

VirtualBox and other boxes are not tested: expect small fixes there, and tell us what they were.

## Prerequisites

- Linux, Nyia Keeper and [Vagrant](https://developer.hashicorp.com/vagrant).
- A provider: libvirt (the `vagrant-libvirt` plugin) or VirtualBox. The default box,
  `alvistack/ubuntu-24.04`, exists for both. Only libvirt was tested.

## The run sequence

1. In the project, ask the assistant: `/nyia-test-vm`. Answer its few questions.
2. It writes `.nyiakeeper/test-vm/Vagrantfile` and `provision.sh` and gives you a report.
3. Copy both files to a directory **outside the project**, for example `~/vms/bakery/`. A `Vagrantfile` is a
   program that runs on your computer. If the assistant could edit it, your next `vagrant up` would run the
   assistant's code outside the container.
4. Read both files. Compare them with the templates in your install:
   `diff -u ~/.config/nyiakeeper/skills/nyia-test-vm/templates/Vagrantfile ~/vms/bakery/Vagrantfile`
5. Make a key pair for this VM only, and copy its public half next to the `Vagrantfile`:

   ```bash
   ssh-keygen -t ed25519 -N '' -C bakery-vm -f ./bakery-vm-key
   cp ./bakery-vm-key.pub ~/vms/bakery/assistant.pub
   ```

6. `cd ~/vms/bakery && vagrant up`. Without `assistant.pub` the `Vagrantfile` stops with a clear message.
7. Read the VM's ssh host-key fingerprint on the hypervisor's own console. It is printed above the login
   prompt, so you do not need to log in.
   - libvirt: `virsh -c qemu:///system console <domain>` (the domain is listed by `virsh list`).
     Press Enter, then Ctrl-D: the text appears again above `login:`. Leave with Ctrl-].
   - VirtualBox: open the VM window from the VirtualBox manager (Show).
8. Pin the host key, and compare it with the console before the first login:

   ```bash
   ssh-keyscan -t ed25519 192.168.56.10 > ./bakery-vm-known_hosts
   ssh-keygen -lf ./bakery-vm-known_hosts        # the fingerprint must equal the console's
   ```

9. Give the assistant access: this VM's private key and the pinned host-key line, and nothing else.

   ```bash
   mkdir -p -m 700 ~/code/bakery/.nyiakeeper/creds/vm-access
   cp ./bakery-vm-key ./bakery-vm-known_hosts ~/code/bakery/.nyiakeeper/creds/vm-access/
   ```

   This key opens this VM only. Anyone who can read the project's Nyia directory can use it. Never reuse one of
   your own keys here.

Nyia hides `.vagrant/` from the assistant, so no file the assistant needs may live there. Keep the output
directory out of git with the line `.nyiakeeper/test-vm/` in `.gitignore`.

## When it does not work

| # | What you see (libvirt) | What to do |
|---|---|---|
| A0 | `Network is already in use by interface ...` at `vagrant up` | Vagrant's own network, 192.168.121.0/24, is taken on your computer. Set `lv.management_network_name` and `lv.management_network_address` in the libvirt part of the `Vagrantfile` |
| A1 | `Connection refused` from the assistant, while ssh from your computer works | the session runs with `network_egress_policy=restrict-local`, so it sits on a Docker bridge, and libvirt refuses connections from there. It works on Nyia's normal network |

## The defaults, and why

| # | Default | Why |
|---|---|---|
| A0 | No shared folder; files are copied in with rsync over ssh | the VM never sees your files |
| A1 | A private (host-only) address | only your computer reaches the VM |
| A2 | An `assistant` user, in no `sudo` or `docker` group, with its key installed as `restrict` | no root, no port forwarding, no agent |
| A3 | Root through ONE helper with a closed list of verbs (`status`, `logs UNIT`, `restart UNIT`) | the root files belong to root; sudoers allows that helper only (checked with `visudo -cf`); a value must match a fixed pattern; the helper never runs a file the assistant can write |
| A4 | A guest firewall on outgoing new connections, by destination | the VM cannot open a connection to your computer or your LAN |
| A5 | IPv6 off, and rejected in the firewall table too | the firewall knows IPv4 only; the reject is a second guard if IPv6 comes back |
| A6 | The host-key fingerprint on the console | you check the key without logging in |
| A7 | Fake secrets only | the VM is not a vault |
| A8 | The passwords of `vagrant` and `root` get the password `*` (no password matches; key login still works with UsePAM off, unlike `passwd -l`), and ssh password login is off | boxes ship `vagrant`/`vagrant`, and `vagrant` has sudo without a password, so `su vagrant` would be a way to root; Vagrant itself uses a key, which still works |
| A9 | The assistant's key is in a root-owned file outside its home; its `app` folder is made by the assistant | a second `vagrant provision` must never let root write through a link the assistant planted; the assistant cannot take `restrict` off its key |

The firewall refuses: the private ranges, the link-local range, the host-only subnet (so your computer's
address), the subnet of the VM's default route (so the provider's gateway and host aliases), and every prefix
in `EXTRA_BLOCKED_PREFIXES` at the top of the `Vagrantfile`. Everything else is allowed, so the internet
works. There is one exception, DNS (port 53, UDP and TCP) to the resolver the VM received from the provider,
read when the script runs. A LAN that uses **public** addresses must be listed in `EXTRA_BLOCKED_PREFIXES`:
the firewall cannot guess it. Every `app-*` unit must run as a non-root user (`User=` in the unit), because `restart` starts it as written. The rules are written to disk and a systemd unit loads them at boot.

## A sample report (defaults unchanged)

```
Files written
  .nyiakeeper/test-vm/Vagrantfile
  .nyiakeeper/test-vm/provision.sh
Differs from the defaults
  Nothing differs from the templates except the settings at the top (name bakery-vm, memory 4096).
What the defaults do not cover
  The firewall covers the VM's own processes, not traffic Docker forwards for containers inside it.
  A LAN on public addresses must be listed in EXTRA_BLOCKED_PREFIXES. The VM is not a vault.
Host steps
  1. Copy both files outside the project. 2. Read them. 3. diff them with the templates.
  4. Make the key, vagrant up, read the fingerprint on the console, pin the host key.
```

## A sample report (one requested difference)

```
Files written
  .nyiakeeper/test-vm/Vagrantfile
  .nyiakeeper/test-vm/provision.sh
Differs from the defaults
  A shared folder was added, as you asked: the VM can write to that folder.
  Helper verb "reset" was added: it runs "docker compose down -v" as root and deletes the app's data.
What the defaults do not cover
  (as above)
Host steps
  (as above)
```

## What this does not protect

- **The VM is not a vault.** The assistant has a normal shell with internet access. Put only test data there.
- **The assistant's code runs in the VM.** If in doubt, run `vagrant destroy` and `vagrant up`: the VM is made
  to be thrown away.
- **Containers inside the VM.** The firewall does not cover traffic that Docker forwards for them.
- **A Vagrantfile written by a session runs on your computer.** Read it first. That is your responsibility, as
  for any project file.
- **Your network, from the Nyia container.** On Linux, a Nyia container can reach your local network by
  default. See [Network Egress](NETWORK_EGRESS.md).

See also the [security model](THREAT_MODEL.md).
