#!/bin/bash
# Runs as root inside the test VM, from the Vagrantfile. A starting point from the nyia-test-vm skill:
# change anything you want. Safe to run again.
set -euo pipefail

ASSISTANT_USER="assistant"
# The Vagrantfile uploads the key into the vagrant user's home, not /tmp: the assistant can write /tmp, so it
# could swap the file before root reads it. Root writes nothing on a path the assistant owns or can replace.
PUBKEY_TMP="/home/vagrant/nyia-assistant.pub"
SSHD_DROPIN="/etc/ssh/sshd_config.d/01-nyia.conf"
KEYS_DIR="/etc/ssh/nyia-authorized_keys"
HOST_ONLY_IP="${NYIA_HOST_ONLY_IP:?set by the Vagrantfile}"
EXTRA_BLOCKED="${NYIA_EXTRA_BLOCKED:-}"
CONF_DIR="/etc/nyia-testvm"
HELPER="/usr/local/sbin/nyia-vm-helper"

die() { echo "provision: $*" >&2; exit 1; }

# ---- 1. Packages ------------------------------------------------------------------------------------
# PROJECT ZONE: add what the project needs. Packages come first, before the firewall closes the LAN.
PROJECT_PACKAGES=""
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
# shellcheck disable=SC2086
apt-get install -y -q nftables rsync openssh-server sudo $PROJECT_PACKAGES

# ---- 2. IPv6 off, and it stays off after a reboot ---------------------------------------------------
# The firewall below only knows IPv4. Without IPv6 there is no second way out.
cat > /etc/sysctl.d/99-nyia-testvm.conf <<'SYSCTL'
net.ipv6.conf.all.disable_ipv6 = 1
net.ipv6.conf.default.disable_ipv6 = 1
SYSCTL
sysctl -p /etc/sysctl.d/99-nyia-testvm.conf >/dev/null
[ "$(sysctl -n net.ipv6.conf.all.disable_ipv6)" = "1" ] || die "could not switch IPv6 off"
# systemd-networkd switches IPv6 on again for each network card at boot, whatever the lines above say
# (measured). It leaves a card alone when that card's own settings want no IPv6 at all.
for net in /run/systemd/network/*.network /etc/systemd/network/*.network; do
    [ -f "$net" ] || continue
    install -d -m 755 -o root -g root "/etc/systemd/network/${net##*/}.d"
    printf '[Network]\nLinkLocalAddressing=no\nIPv6AcceptRA=no\n' > "/etc/systemd/network/${net##*/}.d/99-nyia-testvm.conf"
done

# ---- 3. The assistant user --------------------------------------------------------------------------
# No password, no sudo group, no docker group. Its ssh key is installed with "restrict": no port
# forwarding, no agent, no X11. Root never writes on a path the assistant owns (a link there would turn a
# root write into a write anywhere): the key sits in a root-owned file that sshd is told to read, and the
# work folder is made by the assistant itself.
# Reads the text of "sshd -T -C user=<assistant>,..." ($1). sshd prints AuthorizedKeysFile with %u NOT expanded.
sshd_settings_ok() {
    printf '%s\n' "$1" | grep -qxF "authorizedkeysfile $KEYS_DIR/%u" \
        || die "sshd does not read $KEYS_DIR (does /etc/ssh/sshd_config have an Include for sshd_config.d?)"
    printf '%s\n' "$1" | grep -qx "passwordauthentication no" || die "password login is still on"
}
one_key_file() { [ "$(grep -c '' "$1")" -eq 1 ]; }
KEY_RE='^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)) [A-Za-z0-9+/]+={0,3}( |$)'

id "$ASSISTANT_USER" >/dev/null 2>&1 || useradd --create-home --shell /bin/bash "$ASSISTANT_USER"
# "*" = no password can ever match, and key login still works whether UsePAM is on or off. (passwd -l writes
# "!", and with UsePAM off sshd then refuses key login too: measured, see the plan's measurements-sshd.md.)
usermod -p '*' "$ASSISTANT_USER"
if [ ! -f "$PUBKEY_TMP" ] || [ -L "$PUBKEY_TMP" ] || [ ! -s "$PUBKEY_TMP" ]; then
    die "$PUBKEY_TMP is missing, empty or a link (the Vagrantfile copies assistant.pub there)"
fi
case "$(stat -c %U "$PUBKEY_TMP")" in vagrant|root) ;; *) die "$PUBKEY_TMP has an unexpected owner" ;; esac
one_key_file "$PUBKEY_TMP" || die "assistant.pub must hold exactly one key"
grep -Eq "$KEY_RE" "$PUBKEY_TMP" || die "assistant.pub must be a plain public key line (no options in front)"
ssh-keygen -l -f "$PUBKEY_TMP" >/dev/null || die "assistant.pub is not a valid public key"
KEY_LINE="$(awk '{print $1, $2}' "$PUBKEY_TMP")"
rm -f "$PUBKEY_TMP"

# The key file belongs to root and lives outside the assistant's home, so the assistant can neither edit it
# nor take "restrict" off. sshd reads it for this user only, and password login is off for everybody.
install -d -m 755 -o root -g root "$KEYS_DIR"
printf 'restrict %s\n' "$KEY_LINE" > "$KEYS_DIR/$ASSISTANT_USER.new"
chown root:root "$KEYS_DIR/$ASSISTANT_USER.new"; chmod 0644 "$KEYS_DIR/$ASSISTANT_USER.new"
mv -f "$KEYS_DIR/$ASSISTANT_USER.new" "$KEYS_DIR/$ASSISTANT_USER"
# The file starts with 01- so it wins over a box's own drop-in (sshd keeps the first value it reads). The
# Match block is last, so it cannot catch the global line above it.
cat > "$SSHD_DROPIN" <<SSHD
PasswordAuthentication no
KbdInteractiveAuthentication no
Match User $ASSISTANT_USER
    AuthorizedKeysFile $KEYS_DIR/%u
SSHD
chown root:root "$SSHD_DROPIN"; chmod 0644 "$SSHD_DROPIN"
# Some systems start ssh on demand. Its service can be stopped right now (the package update above does that),
# and then its run folder does not exist: the check below needs it, and there is nothing to reload.
install -d -m 755 -o root -g root /run/sshd
sshd -t || die "sshd does not accept the new settings"
SSHD_EFFECTIVE="$(sshd -T -C "user=$ASSISTANT_USER,host=localhost,addr=127.0.0.1" 2>/dev/null)" || die "sshd -T failed"
sshd_settings_ok "$SSHD_EFFECTIVE"
systemctl try-reload-or-restart ssh.service 2>/dev/null || systemctl try-reload-or-restart sshd.service

# Other accounts: boxes ship "vagrant"/"vagrant" (often root too) and the vagrant user has sudo without a
# password. Locking the passwords means "su vagrant" and "su root" fail for the assistant. Vagrant's own
# login is a key, and the "*" form (see above) does not stop key login, so vagrant ssh and vagrant
# provision keep working. The run sheet lists any other account that still has a password.
usermod -p '*' vagrant 2>/dev/null || true
usermod -p '*' root

# The folder the assistant fills with the project's files (rsync over ssh). Made BY the assistant: root
# never touches it, so a link the assistant plants there gives root nothing. "mkdir -p" leaves an existing
# path alone.
# Not fatal: if the assistant broke it (a dangling link), the provision still reaches the firewall.
runuser -u "$ASSISTANT_USER" -- mkdir -p -m 755 -- "/home/$ASSISTANT_USER/app" \
    || echo "provision: warning: could not make the assistant's work folder (the assistant broke it?)" >&2

# ---- 4. Root, through ONE helper with a closed list of verbs ----------------------------------------
# The helper and the sudoers file belong to root; nobody else can write them. Each verb runs one fixed
# command. A value (a unit name) is accepted only when it matches the pattern written in the helper. The
# helper never runs a script, and never reads a file, that the assistant user can write.
install -d -m 755 -o root -g root "$CONF_DIR"
cat > "$HELPER.new" <<'HELPER_SH'
#!/bin/bash
# Root helper. Verbs: status | logs UNIT | restart UNIT. UNIT looks like app-<name> (no .service).
# "restart" runs the unit's own start command as the unit's user. Every app-* unit must set User= to a
# non-root user: a unit with no User= would run, as root, whatever it starts from the assistant's folder.
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL=C
umask 077
UNIT_RE='^app-[a-z0-9-]{1,32}$'

usage() { echo "usage: nyia-vm-helper status | logs UNIT | restart UNIT" >&2; exit 2; }
unit_ok() { [[ "${1:-}" =~ $UNIT_RE ]] || { echo "refused: unit must match $UNIT_RE" >&2; exit 2; }; }

[ "$#" -ge 1 ] || usage
case "$1" in
    status)  [ "$#" -eq 1 ] || usage
             exec /usr/bin/systemctl list-units --no-pager --plain 'app-*' ;;
    logs)    [ "$#" -eq 2 ] || usage
             unit_ok "$2"
             exec /usr/bin/journalctl --no-pager -n 200 -u "$2.service" ;;
    restart) [ "$#" -eq 2 ] || usage
             unit_ok "$2"
             exec /usr/bin/systemctl restart "$2.service" ;;
    *)       usage ;;
esac
HELPER_SH
chown root:root "$HELPER.new"; chmod 0755 "$HELPER.new"; mv -f "$HELPER.new" "$HELPER"

SUDOERS_TMP="$(mktemp /root/nyia-sudoers.XXXXXX)"
printf '%s ALL=(root) NOPASSWD: %s\n' "$ASSISTANT_USER" "$HELPER" > "$SUDOERS_TMP"
visudo -cf "$SUDOERS_TMP" >/dev/null || { rm -f "$SUDOERS_TMP"; die "sudoers file is not valid"; }
install -m 0440 -o root -g root "$SUDOERS_TMP" "/etc/sudoers.d/nyia-assistant"
rm -f "$SUDOERS_TMP"

# ---- 5. PROJECT ZONE: services, fake data -----------------------------------------------------------
# Put the project's own setup here (units named app-<name>.service, owned by root). Every app-* unit MUST
# set User= to a non-root user (for example the assistant user): the helper's "restart" starts the unit as
# written, and a unit with no User= would run code from the assistant's folder as root. Fake secrets only:
# values like FAKE-api-key-0000. No real token ever goes into this VM.

# ---- 6. Firewall on OUTGOING NEW connections, by destination ----------------------------------------
# Refused: private ranges, link-local, the host-only subnet (so the host's address too), the subnet of the
# default route (so the provider's gateway and host aliases), and EXTRA_BLOCKED. Everything else is allowed,
# so the internet works through the default route. Exceptions: DNS to the resolver the guest really received
# (UDP and TCP port 53), and the DHCP client (UDP 67) so the lease can be renewed. Replies on connections
# the host opened (its ssh session) pass. Only the guest's own processes are covered: traffic that Docker
# forwards for containers in the guest is not.
ip_with_prefix() { printf '%s' "$1" | grep -Eq '^[0-9]{1,3}(\.[0-9]{1,3}){3}/[0-9]{1,2}$'; }
subnet_of_dev() { ip -4 -o route show dev "$1" scope link proto kernel | awk 'NR==1 {print $1}'; }

DEF_DEV="$(ip -4 route show default | awk 'NR==1 {for (i=1;i<NF;i++) if ($i=="dev") print $(i+1)}')"
[ -n "$DEF_DEV" ] || die "no default route"
DEF_SUBNET="$(subnet_of_dev "$DEF_DEV")"
ip_with_prefix "$DEF_SUBNET" || die "cannot find the subnet of the default route ($DEF_DEV)"

HO_DEV="$(ip -4 -o addr show | awk -v ip="$HOST_ONLY_IP" '{split($4,a,"/"); if (a[1]==ip) print $2}' | head -n1)"
[ -n "$HO_DEV" ] || die "no interface has the address $HOST_ONLY_IP"
HO_SUBNET="$(subnet_of_dev "$HO_DEV")"
ip_with_prefix "$HO_SUBNET" || die "cannot find the host-only subnet ($HO_DEV)"

# The resolver the provider's DHCP gave this guest (not the local stub 127.0.0.53). First choice
# systemd-resolved, then the files a box without it keeps; loopback addresses are never used.
nameservers_of() { awk '$1=="nameserver" && $2 !~ /^127\./ && $2 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ {print $2}' "$1" 2>/dev/null || true; }
RESOLVERS="$(resolvectl dns "$DEF_DEV" 2>/dev/null | sed 's/^[^:]*://' | tr ' ' '\n' | grep -E '^[0-9]{1,3}(\.[0-9]{1,3}){3}$' || true)"
[ -n "$RESOLVERS" ] || RESOLVERS="$(nameservers_of /run/systemd/resolve/resolv.conf)"
[ -n "$RESOLVERS" ] || RESOLVERS="$(nameservers_of /etc/resolv.conf)"
[ -n "$RESOLVERS" ] || die "cannot find the resolver the guest received on $DEF_DEV"
DNS_SET="$(printf '%s\n' "$RESOLVERS" | sort -u | paste -sd, - | sed 's/,/, /g')"

BLOCKED="10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, $DEF_SUBNET, $HO_SUBNET"
for p in $EXTRA_BLOCKED; do
    printf '%s' "$p" | grep -Eq '^[0-9]{1,3}(\.[0-9]{1,3}){3}(/[0-9]{1,2})?$' || die "bad prefix in EXTRA_BLOCKED: $p"
    BLOCKED="$BLOCKED, $p"
done

cat > "$CONF_DIR/firewall.nft.new" <<NFT
table inet nyia_testvm
delete table inet nyia_testvm
table inet nyia_testvm {
  # Overlapping prefixes (10.0.2.0/24 inside 10.0.0.0/8) are merged when the set loads.
  set blocked4 {
    type ipv4_addr
    flags interval
    auto-merge
    elements = { $BLOCKED }
  }
  chain output {
    type filter hook output priority 0; policy accept;
    oifname "lo" accept
    meta nfproto ipv6 reject
    ct state established,related accept
    ip daddr { $DNS_SET } udp dport 53 accept
    ip daddr { $DNS_SET } tcp dport 53 accept
    udp sport 68 udp dport 67 accept
    ip daddr @blocked4 ct state new reject
  }
}
NFT
chown root:root "$CONF_DIR/firewall.nft.new"; chmod 0644 "$CONF_DIR/firewall.nft.new"
nft -c -f "$CONF_DIR/firewall.nft.new" || die "the firewall rules do not parse"
mv -f "$CONF_DIR/firewall.nft.new" "$CONF_DIR/firewall.nft"

cat > /etc/systemd/system/nyia-testvm-firewall.service <<'UNIT'
[Unit]
Description=Nyia test VM firewall (outgoing new connections)
DefaultDependencies=no
Before=network-pre.target
After=nftables.service
PartOf=nftables.service
Wants=network-pre.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/nft -f /etc/nyia-testvm/firewall.nft

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable nyia-testvm-firewall.service >/dev/null
systemctl restart nyia-testvm-firewall.service

# ---- 7. The host-key fingerprint on the console, before the login prompt ----------------------------
# Read it on the hypervisor's own console (not over the network), then compare it with what you pin.
HOSTKEY_PUB="/etc/ssh/ssh_host_ed25519_key.pub"
[ -s "$HOSTKEY_PUB" ] || die "no ssh ed25519 host key"
FINGERPRINT="$(ssh-keygen -lf "$HOSTKEY_PUB" | awk '{print $2}')"
cat > /etc/issue <<ISSUE
\\S \\l
Nyia test VM. ssh host key (ed25519): $FINGERPRINT
Compare it with the key you pin on your computer before the first login.

ISSUE
# "virsh console" is the serial port, and many boxes start no login prompt there: it stays empty. Only when the
# port is real (VirtualBox adds none). Nobody can log in on it: no account has a password.
if stty -F /dev/ttyS0 >/dev/null 2>&1; then
    systemctl enable --now serial-getty@ttyS0.service >/dev/null 2>&1 \
        || echo "provision: warning: no login prompt on the serial console" >&2
fi
agetty --reload 2>/dev/null || true # show it on a console that is already open, without a reboot

echo "provision: done. host key $FINGERPRINT"
