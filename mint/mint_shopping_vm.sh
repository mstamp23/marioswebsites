#!/usr/bin/env bash
# =============================================================================
#  mint_shopping_vm.sh
#  Hardened Linux Mint 27 XFCE VM (GUEST) μόνο για online αγορές
#
#  ΤΡΕΧΕΙ ΜΕΣΑ ΣΤΟ VM, ΟΧΙ ΣΤΟΝ HOST. Ως κανονικός χρήστης:
#      bash mint_shopping_vm.sh            # πλήρης εκτέλεση
#      bash mint_shopping_vm.sh --audit    # μόνο έλεγχος
# =============================================================================
set -uo pipefail

# ============================== ΡΥΘΜΙΣΕΙΣ ===================================
CLEAR_ON_EXIT="yes"   # "yes" = ο Firefox σβήνει cookies/history στο κλείσιμο (login κάθε φορά)
KEEP_SPICE="yes"      # "yes" = κρατά το spice-vdagent (αυτόματη ανάλυση). Clipboard: κλείσ' το από τον host

LOG="$HOME/mint_shopping_vm-$(date +%Y%m%d-%H%M%S).log"
PROBLEMS=()

hdr()  { printf '\n========== %s ==========\n' "$*"; }
good() { printf '  [OK] %s\n' "$*"; }
warn() { printf '  [!!] %s\n' "$*"; PROBLEMS+=("$*"); }
die()  { printf '\nΣΦΑΛΜΑ: %s\n' "$*" >&2; exit 1; }

apt_get() {
  sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a \
    apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold "$@"
}

put() { sudo install -d "$(dirname "$1")" && sudo tee "$1" >/dev/null; }

CRIT='^(xorg|xserver-xorg|xserver-xorg-core|xinit|xfce4-session|xfce4-panel|xfce4-settings|xfwm4|xfdesktop4|thunar|lightdm|slick-greeter|network-manager|firefox|ufw|sudo|sudo-rs|systemd|apt|dpkg|mintupdate|mintsources|linux-.*|grub-.*)(:[a-z0-9]+)?$'

safe_purge() {  # ένα-ένα, με προσομοίωση πρώτα
  local p sim gone
  for p in $(dpkg-query -W -f='${binary:Package} ${db:Status-Status}\n' "$@" 2>/dev/null | awk '$2=="installed"{print $1}'); do
    sim=$(apt-get -s purge "$p" 2>&1)
    gone=$(awk '/^(Purg|Remv) /{print $2}' <<<"$sim")
    if grep -qE "$CRIT" <<<"$gone" || grep -q '^Inst ' <<<"$sim"; then
      warn "δεν αφαιρέθηκε (μη ασφαλές): $p"
    elif apt_get purge "$p" >/dev/null 2>&1; then
      good "αφαιρέθηκε: $p"
    else
      warn "αποτυχία αφαίρεσης: $p"
    fi
  done
}

# ============================== ΕΛΕΓΧΟΙ =====================================
preflight() {
  [[ $EUID -ne 0 ]] || die "Μην το τρέχεις ως root."
  local virt; virt=$(systemd-detect-virt 2>/dev/null || true)
  [[ "$virt" == "kvm" || "$virt" == "qemu" ]] || die "Δεν είσαι μέσα σε KVM/QEMU VM. ΜΗΝ το τρέξεις στον host."
  # shellcheck disable=SC1091
  . /etc/os-release
  [[ "${ID:-}" == "linuxmint" && "${VERSION_ID%%.*}" == "27" ]] || die "Θέλει Linux Mint 27."
  CODENAME="${UBUNTU_CODENAME:?δεν βρέθηκε UBUNTU_CODENAME}"
  GW=$(ip -4 route show default | awk '{print $3; exit}')
  [[ -n "$GW" ]] || die "Δεν βρέθηκε gateway (έλεγξε το δίκτυο του VM)."
  sudo -v || die "Χρειάζεται sudo."
}

# ============================== 1) DEBLOAT ==================================
debloat() {
  hdr "1) Αφαίρεση περιττών"
  apt_get update >/dev/null 2>&1 || warn "apt update με προβλήματα"
  safe_purge openssh-server avahi-daemon ipp-usb cups cups-browsed cups-daemon bluez blueman \
    modemmanager smbclient cifs-utils samba-common-bin warpinator transmission-gtk hypnotix \
    webapp-manager thunderbird simple-scan 'libreoffice*' flatpak snapd qemu-guest-agent \
    telnet ftp tnftp
  [[ "$KEEP_SPICE" == "yes" ]] || safe_purge spice-vdagent
  put /etc/apt/preferences.d/no-snap-flatpak.pref <<'PIN'
Package: snapd flatpak
Pin: release a=*
Pin-Priority: -1
PIN
}

# ============================== 2) FIREFOX ==================================
firefox_setup() {
  hdr "2) Firefox από το repo της Mozilla"
  local tmp got want="35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3"
  tmp=$(mktemp -d)
  wget -q https://packages.mozilla.org/apt/repo-signing-key.gpg -O "$tmp/moz.asc" || die "Αποτυχία λήψης Mozilla key."
  got=$(GNUPGHOME="$tmp" gpg --show-keys --with-colons "$tmp/moz.asc" 2>/dev/null | awk -F: '/^fpr:/{print $10; exit}')
  [[ "$got" == "$want" ]] || die "Λάθος fingerprint στο Mozilla key: $got"
  sudo install -D -m 0644 "$tmp/moz.asc" /etc/apt/keyrings/packages.mozilla.org.asc
  rm -rf "$tmp"
  echo "deb [signed-by=/etc/apt/keyrings/packages.mozilla.org.asc] https://packages.mozilla.org/apt mozilla main" \
    | put /etc/apt/sources.list.d/mozilla.list
  put /etc/apt/preferences.d/mozilla <<'PIN'
Package: firefox*
Pin: origin packages.mozilla.org
Pin-Priority: 1000
PIN
  apt_get update >/dev/null 2>&1 || warn "apt update με προβλήματα"
  apt_get install --allow-downgrades firefox firefox-l10n-el >/dev/null 2>&1 \
    && good "Firefox εγκατεστημένος" || warn "αποτυχία εγκατάστασης Firefox"

  local sanitize="false"
  [[ "$CLEAR_ON_EXIT" == "yes" ]] && sanitize='{ "Cache": true, "Cookies": true, "FormData": true, "History": true, "Sessions": true }'
  put /etc/firefox/policies/policies.json <<JSON
{
  "policies": {
    "DisableTelemetry": true,
    "DisableFirefoxStudies": true,
    "DisableFirefoxAccounts": true,
    "DisableAppUpdate": true,
    "DisableFormHistory": true,
    "PasswordManagerEnabled": false,
    "OfferToSaveLogins": false,
    "AutofillCreditCardEnabled": false,
    "AutofillAddressEnabled": false,
    "HttpsOnlyMode": "force_enabled",
    "PopupBlocking": { "Default": true },
    "EnableTrackingProtection": { "Value": true, "Cryptomining": true, "Fingerprinting": true },
    "Permissions": {
      "Camera": { "BlockNewRequests": true },
      "Microphone": { "BlockNewRequests": true },
      "Location": { "BlockNewRequests": true },
      "Notifications": { "BlockNewRequests": true }
    },
    "SanitizeOnShutdown": $sanitize,
    "ExtensionSettings": {
      "*": { "installation_mode": "blocked" },
      "langpack-el@firefox.mozilla.org": { "installation_mode": "allowed" },
      "uBlock0@raymondhill.net": {
        "installation_mode": "force_installed",
        "install_url": "https://addons.mozilla.org/firefox/downloads/latest/ublock-origin/latest.xpi"
      }
    }
  }
}
JSON
  python3 -m json.tool /etc/firefox/policies/policies.json >/dev/null 2>&1 \
    && good "Firefox policies + uBlock Origin" || warn "άκυρο policies.json"
}

# ============================== 3) UPDATES ==================================
updates() {
  hdr "3) Αναβάθμιση και αυτόματα updates"
  if grep -qE '^(Remv|Purg) ' < <(apt-get -s full-upgrade 2>&1); then
    warn "το full-upgrade θα αφαιρούσε πακέτα, δεν έτρεξε"
  else
    apt_get full-upgrade >/dev/null 2>&1 && good "full-upgrade" || warn "αποτυχία full-upgrade"
  fi
  apt_get install ufw unattended-upgrades >/dev/null 2>&1 || die "Δεν εγκαταστάθηκαν ufw/unattended-upgrades."
  put /etc/apt/apt.conf.d/52unattended-upgrades-local <<CONF
#clear Unattended-Upgrade::Allowed-Origins;
#clear Unattended-Upgrade::Origins-Pattern;
Unattended-Upgrade::Origins-Pattern {
    "origin=Ubuntu,archive=${CODENAME}-security";
    "site=packages.mozilla.org";
};
CONF
  put /etc/apt/apt.conf.d/20auto-upgrades <<'CONF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
CONF
  good "αυτόματα security + Firefox updates"
}

# ============================== 4) HARDENING ================================
hardening() {
  hdr "4) Kernel hardening"
  put /etc/sysctl.d/99-hardening.conf <<'CONF'
kernel.kptr_restrict = 2
kernel.dmesg_restrict = 1
kernel.unprivileged_bpf_disabled = 1
net.core.bpf_jit_harden = 2
kernel.kexec_load_disabled = 1
kernel.yama.ptrace_scope = 2
kernel.perf_event_paranoid = 3
kernel.sysrq = 0
dev.tty.ldisc_autoload = 0
fs.suid_dumpable = 0
fs.protected_hardlinks = 1
fs.protected_symlinks = 1
fs.protected_fifos = 2
fs.protected_regular = 2
net.ipv4.tcp_syncookies = 1
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.all.accept_source_route = 0
net.ipv6.conf.all.disable_ipv6 = 1
net.ipv6.conf.default.disable_ipv6 = 1
net.ipv6.conf.lo.disable_ipv6 = 0
CONF
  sudo sysctl --system >/dev/null 2>&1 && good "sysctl" || warn "sysctl"
  put /etc/modprobe.d/99-hardening.conf <<'CONF'
install dccp /bin/false
install sctp /bin/false
install rds /bin/false
install tipc /bin/false
install cramfs /bin/false
install usb-storage /bin/false
install firewire-core /bin/false
CONF
  put /etc/systemd/coredump.conf.d/99-disable.conf <<'CONF'
[Coredump]
Storage=none
ProcessSizeMax=0
CONF
  good "modules / core dumps"
}

# ============================== 5) FIREWALL =================================
firewall() {
  hdr "5) UFW μέσα στο VM (gateway: $GW)"
  sudo ufw --force reset >/dev/null
  sudo ufw default deny incoming >/dev/null
  sudo ufw default deny outgoing >/dev/null
  sudo ufw default deny routed >/dev/null
  # Η σειρά έχει σημασία: πρώτα DNS/DHCP στον gateway, μετά μπλοκ στα private, μετά web
  sudo ufw allow out to "$GW" port 53 >/dev/null
  sudo ufw allow out to "$GW" port 67 proto udp >/dev/null
  local n
  for n in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16 100.64.0.0/10; do
    sudo ufw deny out to "$n" >/dev/null
  done
  sudo ufw allow out 80/tcp >/dev/null
  sudo ufw allow out 443/tcp >/dev/null
  sudo ufw allow out 443/udp >/dev/null
  sudo ufw allow out 123/udp >/dev/null
  sudo ufw --force enable >/dev/null && good "UFW: μόνο web, DNS, NTP προς τα έξω" || warn "UFW δεν ενεργοποιήθηκε"
  sudo systemctl enable ufw >/dev/null 2>&1
}

# ============================== AUDIT =======================================
check() { if eval "$2" >/dev/null 2>&1; then good "$1"; else warn "$1: ΑΠΕΤΥΧΕ"; fi; }

audit() {
  hdr "ΕΛΕΓΧΟΣ"
  check "UFW ενεργό, deny in/out" "sudo ufw status verbose | grep 'deny (incoming), deny (outgoing)'"
  check "AppArmor ενεργό" "sudo aa-status --enabled"
  check "ptrace_scope = 2" "[[ \$(sysctl -n kernel.yama.ptrace_scope) -eq 2 ]]"
  check "Χωρίς SSH server" "! dpkg -s openssh-server"
  check "Firefox policies" "python3 -m json.tool /etc/firefox/policies/policies.json"
  check "HTTPS προς internet δουλεύει" "curl -4 -sI --max-time 15 https://www.mozilla.org"
  check "Χωρίς shared folders" "! grep -E ' (virtiofs|9p) ' /proc/mounts"
  echo "  Θύρες που ακούν εκτός loopback:"
  ss -H -tuln | awk '$5 !~ /^127\./ && $5 !~ /^\[::1\]/ {print "     "$1" "$5}'
}

# ============================== MAIN ========================================
exec > >(tee -a "$LOG") 2>&1
preflight
case "${1:-}" in
  --audit) audit ;;
  "")      debloat; firefox_setup; updates; hardening; firewall; audit ;;
  *)       die "Άγνωστη επιλογή: $1" ;;
esac

hdr "ΤΕΛΟΣ"
if (( ${#PROBLEMS[@]} )); then
  printf '  Χρειάζονται προσοχή:\n'; printf '   - %s\n' "${PROBLEMS[@]}"
else
  echo "  Όλα OK."
fi
echo "  Log: $LOG"
echo "  Κάνε reboot."
