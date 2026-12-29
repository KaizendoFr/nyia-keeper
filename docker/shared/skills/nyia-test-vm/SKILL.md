---
name: nyia-test-vm
description: Help a user build a safe test virtual machine (VM) for an AI assistant. Gives the assistant two templates, a Vagrantfile and a provision script, asks a few questions, writes both files for the project in .nyiakeeper/test-vm/, and reports what differs from the safe defaults. A helper, never a gate: the user may ask for anything. Use when a user wants the assistant to run its own tests in a VM.
---

# Nyia Test VM - a starting point for a test VM

When invoked, help the user get a test VM that the assistant can use without risk to the host. The
templates in `templates/` (next to this file) are a base with safe defaults. You write the two files for
this project. You refuse nothing: if the user asks for a shared folder, a different network or more root
commands, do it, and list it in the report.

```
/nyia-test-vm [what the VM is for]
```

You cannot create the VM. You write files. The user reads them, copies them outside the project and runs
`vagrant up` on the host.

## A) Ask the few questions (skip what the user already said)

1. **Name** of the VM (short, letters and digits).
2. **Box** (the base system image). Default in the template: `alvistack/ubuntu-24.04`.
3. **Memory** in MB, and CPUs. Default: 2048 and 2.
4. **What the project needs installed** in the VM (packages, services, test data).
5. **Which root commands you need later.** The default helper has three: `status`, `logs UNIT`,
   `restart UNIT` (units named `app-<name>`). Add a verb only for what you will really need.
6. **Anything special** the user wants (a port, a shared folder, another network).

## B) Start from the templates

Read `templates/Vagrantfile` and `templates/provision.sh` fully. Their comments say why each default is
there. Copy them as your base. Do not rewrite them from memory.

## C) Write the files for this project

Write to `.nyiakeeper/test-vm/` in the project: `Vagrantfile` and `provision.sh`.

- Change the settings at the top of the Vagrantfile (name, box, memory, address).
- Put the project's packages in `PROJECT_PACKAGES` and its setup in the PROJECT ZONE of the script.
- Add helper verbs only in the helper's `case`. Each verb runs one fixed command line. A verb that takes a
  value checks it against a fixed pattern written in the helper.
- Every `app-*` unit you write sets `User=` to a non-root user (the helper's `restart` starts it as written; a
  unit with no `User=` would run the assistant's code as root). If the user wants a root unit, list it under
  "Differs from the defaults".
- Fake secrets only, like `FAKE-api-key-0000`. Never put a real token in these files.
- Check what you wrote: `bash -n provision.sh`, `shellcheck provision.sh` and `ruby -c Vagrantfile` when
  those tools exist in this session.

Tell the user the one line that keeps the directory out of git: `.nyiakeeper/test-vm/` in `.gitignore`. Add
it yourself only if it is not there. Tell them also: Nyia hides `.vagrant/` from the assistant, so no key or
file you need may live there.

## D) ssh trust (you create no key; you print the commands)

The user runs these on the host, in order. One key pair is made for this VM only.

```bash
# 1. The key pair, with no passphrase. It opens this VM and nothing else.
ssh-keygen -t ed25519 -N '' -C <name>-vm -f ./<name>-vm-key
# 2. The public half goes next to the copied Vagrantfile, under this fixed name.
cp ./<name>-vm-key.pub <vm-directory>/assistant.pub
# 3. Create the VM. The provision script installs that public key for the user "assistant".
cd <vm-directory> && vagrant up
# 4. Read the host-key fingerprint on the hypervisor's own console, before the login prompt:
#      libvirt:     virsh -c qemu:///system console <domain>      (see `virsh list`)
#                   press Enter, then Ctrl-D: the text appears again above "login:". Leave with Ctrl-].
#      VirtualBox:  open the VM window from the VirtualBox manager (Show)
#    Then pin the VM's host key and compare it with that fingerprint before the first login:
ssh-keyscan -t ed25519 192.168.56.10 > ./<name>-vm-known_hosts
ssh-keygen -lf ./<name>-vm-known_hosts      # must equal the console line
# 5. Give the assistant access: this VM's private key and the pinned host-key line, and nothing else.
mkdir -p -m 700 <project>/.nyiakeeper/creds/vm-access
cp ./<name>-vm-key ./<name>-vm-known_hosts <project>/.nyiakeeper/creds/vm-access/
```

Then the assistant connects with only these two files:

```bash
ssh -i .nyiakeeper/creds/vm-access/<name>-vm-key -o IdentitiesOnly=yes -o IdentityAgent=none \
    -o UserKnownHostsFile=.nyiakeeper/creds/vm-access/<name>-vm-known_hosts -o StrictHostKeyChecking=yes \
    assistant@192.168.56.10 <command>
```

This works on Nyia's normal network. With `network_egress_policy=restrict-local` it does not on libvirt: the
session then sits on a Docker bridge, and libvirt refuses connections from there to the VM.

No other host key, agent socket or credential goes to the box. Say plainly: this key opens this VM only;
anyone who can read the project's Nyia directory can use it.

## E) The report

Short and factual. Use exactly these headings.

### Files written
The paths, one per line.

### Differs from the defaults
ONE list. Each line: what differs, and its consequence in one sentence, with no judgement. Example: "A shared
folder was added, as you asked: the VM can write to that folder." Write "Nothing differs from the
templates except the settings at the top" when that is true. To find the differences, compare with the
templates: `diff -u <templates>/Vagrantfile .nyiakeeper/test-vm/Vagrantfile` and the same for `provision.sh`.

### What the defaults do not cover
Say it in the report: the firewall covers the guest's own processes, not traffic that Docker forwards for
containers inside it; a LAN that uses public addresses must be listed in `EXTRA_BLOCKED_PREFIXES`; the VM
is not a vault, so only test data belongs in it.

### Host steps
1. Copy both files to a directory OUTSIDE the project, for example `~/vms/<name>/`. A Vagrantfile is a
   program that runs on the host; if the assistant could edit it, your next `vagrant up` would run its code.
2. Read both files.
3. Compare them with the templates in the host install:
   `diff -u ~/.config/nyiakeeper/skills/nyia-test-vm/templates/Vagrantfile ~/vms/<name>/Vagrantfile`
   (and `provision.sh`).
4. Run the ssh trust steps of D), then `vagrant up`.

## Rules

- A helper, never a gate: refuse nothing, check nothing by force, block nobody.
- The user's own words win over a default. Report the difference.
- Create no key. Print the commands.
- Never run `vagrant`, `virsh` or a hypervisor: the VM is made on the host by the user.
