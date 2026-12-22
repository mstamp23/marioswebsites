#!/usr/bin/env bash
# =============================================================================
#  mint_perfection.sh
#  Linux Mint 27 XFCE: debloat + repos + update/upgrade + εφαρμογές + NVIDIA
#                      + privacy + hardening + τελικός έλεγχος
#
#  Σύστημα-στόχος: i9-13900F, Asus Prime Z790M-Plus, GTX 1650, Samsung 980 Pro
#
#  Χρήση (ως ΚΑΝΟΝΙΚΟΣ χρήστης, ΟΧΙ root):
#      bash mint_perfection.sh              # πλήρης εκτέλεση
#      bash mint_perfection.sh --no-reboot  # χωρίς αυτόματο reboot στο τέλος
#      bash mint_perfection.sh --audit      # μόνο έλεγχος (δεν αλλάζει τίποτα)
#      bash mint_perfection.sh --force      # παράκαμψη ελέγχου "είναι Mint 27;"
#
#  Φιλοσοφία "όλα yes": δεν υπάρχουν ερωτήσεις. Κάθε βήμα κάνει ΠΡΩΤΑ
#  προσομοίωση (apt-get -s). Αν η προσομοίωση είναι καθαρή, προχωράει μόνο του.
#  Αν δεν είναι (κρίσιμα πακέτα, νέες ανεπιθύμητες εγκαταστάσεις), το βήμα
#  ΠΑΡΑΛΕΙΠΕΤΑΙ και καταγράφεται στην τελική αναφορά, αντί να σπάσει το σύστημα.
# =============================================================================
set -uo pipefail

# ============================== ΡΥΘΜΙΣΕΙΣ ===================================
INSTALL_SCREENSAVER="no"        # "yes" => xfce4-screensaver (για Super+L / κλείδωμα οθόνης)
EXTRA_PACKAGES=()               # π.χ. (smartmontools nvme-cli)
INSTALL_RISTRETTO="yes"         # προβολή εικόνων (ristretto, από το Ubuntu archive)
KEEPASSXC_SOURCE="ppa"          # "ppa" = επίσημο upstream PPA (νεότερη έκδοση) | "ubuntu" = archive | "no" = όχι KeePassXC
AUTO_UPDATE_MINT_REPO="no"      # "no" = δεν μπαίνουν όλα τα components του Mint (main/backport κ.λπ.) στα αυτόματα updates
AUTO_UPDATE_MINT_UPSTREAM="yes" # "yes" = μόνο το component=upstream του Mint (π.χ. Thunderbird) στα αυτόματα updates
AUTO_UPDATE_THIRD_PARTY="yes"   # αυτόματα updates και από τα repos των Firefox/Chrome/Thunderbird/KeePassXC (όχι μόνο Ubuntu security)
AUTO_REBOOT="yes"               # reboot στο τέλος (με αντίστροφη μέτρηση)
REBOOT_DELAY=30                 # δευτερόλεπτα πριν το reboot (Ctrl+C για ακύρωση)
DISABLE_IPV6="yes"              # το loopback ::1 μένει πάντα ενεργό
ENABLE_UNATTENDED="yes"         # αυτόματα security updates (μόνο Ubuntu security)
DISABLE_FWUPD_REFRESH="no"      # "yes" αν ΔΕΝ θες firmware updates από LVFS
VM_ISOLATION="yes"              # "yes" => ξεχωριστό NAT δίκτυο ανά VM + vmguard (κόβει VM→host/LAN/VM). "no" => κανένας κανόνας VM
VM_NETS=(torrent bank1 bank2 bank3 bank4)   # ένα δίκτυο ανά VM: vm-<όνομα> σε virbr1.. και 192.168.101.0/24..
INSTALL_UPGRADE_BUTTON="yes"    # εικονίδιο "System Full Upgrade" χωρίς κωδικό
CONFIGURE_TIMESHIFT="yes"       # snapshots συστήματος: 2 εβδομαδιαία + 2 μηνιαία (χωρίς home και δίσκους VMs)
AUTO_MONTHLY_FULL_UPGRADE="yes" # αθόρυβο full-upgrade μία φορά τον μήνα (θέλει INSTALL_UPGRADE_BUTTON="yes")
START_DELAY=10                  # δευτερόλεπτα αναμονής πριν ξεκινήσει (Ctrl+C για ακύρωση)

# ============================== ΒΟΗΘΗΤΙΚΑ ===================================
MODE="full"
FORCE_OS="no"
TS=$(date +%Y%m%d-%H%M%S)
LOG="$HOME/mint_perfection-$TS.log"
BKDIR="$HOME/.mint_perfection/backup-$TS"
SKIPPED=()
NOTES=()
PASS=0
FAIL=0
KEEP_PID=""
MAINPID=$$

say()  { printf '%s\n' "$*"; }
hdr()  { printf '\n==================== %s ====================\n' "$*"; }
info() { printf '  [..] %s\n' "$*"; }
good() { printf '  [OK] %s\n' "$*"; }
warn() { printf '  [!!] %s\n' "$*"; }
skip() { SKIPPED+=("$1"); warn "ΠΑΡΑΛΕΙΠΕΤΑΙ: $1"; }
note() { NOTES+=("$*"); }
die()  { printf '\nΣΦΑΛΜΑ: %s\n' "$*" >&2; exit 1; }
res()  { if [[ "$2" -eq 0 ]]; then say "  [PASS] $1"; PASS=$((PASS+1)); else say "  [FAIL] $1"; FAIL=$((FAIL+1)); fi; }

usage() { sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; }

apt_get() {
  sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a NEEDRESTART_SUSPEND=1 \
    apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold "$@"
}

bkp() {  # bkp <αρχείο>  (αντίγραφο του πρωτοτύπου πριν αλλάξει)
  [[ -e "$1" ]] && sudo cp -a --parents "$1" "$BKDIR/" 2>/dev/null
  return 0
}

write_file() {  # write_file <path>   (περιεχόμενο από stdin)
  local f="$1"
  bkp "$f"
  sudo install -d "$(dirname "$f")"
  sudo tee "$f" >/dev/null
}

write_json() {  # write_json <path>   (stdin = JSON, ελέγχεται πριν γραφτεί)
  local f="$1" tmp
  tmp=$(mktemp)
  cat > "$tmp"
  if python3 -m json.tool "$tmp" >/dev/null 2>&1; then
    write_file "$f" < "$tmp"
    good "γράφτηκε: $f"
  else
    warn "άκυρο JSON, παραλείπεται: $f"
  fi
  rm -f "$tmp"
}

installed_pkgs() {  # επιστρέφει όσα από τα ορίσματα/globs είναι εγκατεστημένα (με αρχιτεκτονική)
  dpkg-query -W -f='${binary:Package}\t${Status}\n' "$@" 2>/dev/null \
    | awk -F'\t' '$2 ~ /install ok installed/ {print $1}' | sort -u
}

# Κρίσιμα πακέτα: αν μια προσομοίωση αφαίρεσης τα αγγίζει, το βήμα ΠΑΡΑΛΕΙΠΕΤΑΙ.
CRIT_NAMES='xserver-xorg|xserver-xorg-core|xserver-xorg-input-libinput|xinit|x11-xserver-utils|xfce4-panel|xfce4-session|xfce4-settings|xfwm4|xfdesktop4|thunar|thunar-data|lightdm|slick-greeter|network-manager|network-manager-gnome|xfce4-terminal|xed|timeshift|thunderbird|google-chrome-stable|sudo|sudo-rs|systemd|systemd-sysv|apt|dpkg|spice-vdagent|gvfs|gvfs-backends|gvfs-daemons|udisks2|xfce-polkit|polkitd|pipewire|wireplumber|pavucontrol|mintsystem|mintupdate|mintinstall|mintsources|mintreport|mintdrivers|xapp-sn-watcher|xfce4-power-manager|xfce4-notifyd|xfce4-pulseaudio-plugin|xdg-desktop-portal|xdg-desktop-portal-gtk|ufw|libc6|libsystemd0|shim-signed|ubuntu-drivers-common|cryptsetup|cryptsetup-initramfs|efibootmgr|dbus|dbus-daemon|dbus-user-session|udev|bash|coreutils|libpam-runtime|login|passwd'
CRIT="^(${CRIT_NAMES}|linux-image-.*|linux-modules-.*|linux-headers-.*|linux-firmware.*|grub-.*)(:[a-z0-9]+)?$"
# Πακέτα που ΔΕΝ πρέπει να επιστρέψουν ως εξαρτήσεις κατά τις εγκαταστάσεις
BADPKG='^(avahi-daemon|libnss-mdns|ipp-usb|cups|cups-browsed|cups-daemon|bluez|blueman|snapd|flatpak|modemmanager|thermald|fprintd|brltty|gamemode|gamemode-daemon|yt-dlp)(:[a-z0-9]+)?$|:i386$'

purge_group() {  # purge_group <όνομα> <πακέτα/globs...>
  local name="$1"; shift
  local -a targets=()
  mapfile -t targets < <(installed_pkgs "$@")
  if (( ${#targets[@]} == 0 )); then info "[$name] τίποτα προς αφαίρεση"; return 0; fi

  local out purged inst bad
  out=$(sudo apt-get -s purge "${targets[@]}" 2>&1)
  purged=$(awk '/^Purg /{print $2}' <<<"$out" | sort -u)
  inst=$(awk '/^Inst /{print $2}' <<<"$out" | sort -u)
  bad=$(grep -E "$CRIT" <<<"$purged" || true)
  if grep -qi 'essential packages' <<<"$out"; then bad+=$'\n(essential πακέτα)'; fi

  if [[ -n "$bad" || -n "$inst" ]]; then
    warn "[$name] ύποπτη προσομοίωση:"
    [[ -n "$bad"  ]] && sed 's/^/        κρίσιμο: /' <<<"$bad"
    [[ -n "$inst" ]] && sed 's/^/        θα εγκαθιστούσε: /' <<<"$inst"
    skip "αφαίρεση [$name]"
    return 1
  fi
  info "[$name] αφαιρούνται $(grep -c . <<<"$purged") πακέτα"
  if apt_get purge "${targets[@]}" >/dev/null 2>&1; then good "[$name] αφαιρέθηκε"; else skip "αφαίρεση [$name] (αποτυχία apt)"; return 1; fi
}

install_group() {  # install_group <όνομα> <πακέτα...>
  local name="$1"; shift
  local -a pkgs=()
  local p cand
  for p in "$@"; do
    cand=$(apt-cache policy "$p" 2>/dev/null | awk '/Candidate:/{print $2}')
    if [[ -n "$cand" && "$cand" != "(none)" ]]; then pkgs+=("$p"); else warn "[$name] δεν υπάρχει στα repos: $p"; fi
  done
  if (( ${#pkgs[@]} == 0 )); then skip "εγκατάσταση [$name] (κανένα διαθέσιμο πακέτο)"; return 1; fi

  local opt out inst bad rem used=""
  for opt in "" "--no-install-recommends"; do
    # shellcheck disable=SC2086
    out=$(sudo apt-get -s install $opt "${pkgs[@]}" 2>&1)
    inst=$(awk '/^Inst /{print $2}' <<<"$out" | sort -u)
    bad=$(grep -E "$BADPKG" <<<"$inst" || true)
    rem=$(grep -E '^(Remv|Purg) ' <<<"$out" || true)
    if [[ -z "$bad" && -z "$rem" ]]; then used="ok:$opt"; break; fi
  done
  if [[ "$used" != ok:* ]]; then
    warn "[$name] η εγκατάσταση θα έφερνε ανεπιθύμητα πακέτα ή θα αφαιρούσε κάτι:"
    [[ -n "$bad" ]] && sed 's/^/        ανεπιθύμητο: /' <<<"$bad"
    [[ -n "$rem" ]] && sed 's/^/        /' <<<"$rem"
    skip "εγκατάσταση [$name]"
    return 1
  fi
  opt="${used#ok:}"
  info "[$name] εγκαθίστανται $(grep -c . <<<"$inst") πακέτα ${opt:+(με $opt)}"
  # shellcheck disable=SC2086
  if apt_get install $opt "${pkgs[@]}" >/dev/null 2>&1; then good "[$name] εγκαταστάθηκε"; else skip "εγκατάσταση [$name] (αποτυχία apt)"; return 1; fi
}

cleanup() { [[ -n "$KEEP_PID" ]] && kill "$KEEP_PID" 2>/dev/null; return 0; }

# ============================== ΕΛΕΓΧΟΙ ΠΡΙΝ ΤΗΝ ΕΚΤΕΛΕΣΗ ====================
preflight() {
  hdr "0) ΠΡΟΕΛΕΓΧΟΙ"
  [[ $EUID -ne 0 ]] || die "Μην τρέχεις το script ως root. Τρέξε το ως κανονικός χρήστης (χρησιμοποιεί sudo)."
  command -v sudo >/dev/null || die "Δεν βρέθηκε το sudo."

  # shellcheck disable=SC1091
  . /etc/os-release
  UBU_CODENAME="${UBUNTU_CODENAME:-}"
  if [[ "${ID:-}" == "linuxmint" && "${VERSION_ID%%.*}" == "27" ]]; then
    good "Linux Mint $VERSION_ID (βάση Ubuntu: ${UBU_CODENAME:-άγνωστη})"
  elif [[ "$FORCE_OS" == "yes" ]]; then
    warn "Δεν είναι Linux Mint 27 (${PRETTY_NAME:-?}), αλλά δόθηκε --force"
  else
    die "Το script είναι για Linux Mint 27 (βρέθηκε: ${PRETTY_NAME:-άγνωστο}). Χρησιμοποίησε --force αν είσαι σίγουρος."
  fi
  [[ -n "$UBU_CODENAME" ]] || die "Δεν βρέθηκε UBUNTU_CODENAME στο /etc/os-release."

  [[ -d /sys/firmware/efi ]] && good "Εκκίνηση UEFI" || warn "Δεν είναι UEFI boot"
  if command -v mokutil >/dev/null 2>&1; then
    mokutil --sb-state 2>&1 | head -1 | sed 's/^/  [..] /'
  fi
  local virt; virt=$(systemd-detect-virt 2>/dev/null || true)
  if [[ -n "$virt" && "$virt" != "none" ]]; then info "Τρέχει μέσα σε VM ($virt): το βήμα NVIDIA θα παραλειφθεί αν δεν υπάρχει GPU"; else good "Φυσικό μηχάνημα"; fi
  if lsblk -no TYPE 2>/dev/null | grep -q '^crypt$'; then
    good "Το σύστημα χρησιμοποιεί κρυπτογράφηση δίσκου (LUKS)"
  else
    warn "ΔΕΝ υπάρχει κρυπτογράφηση δίσκου (LUKS). Δεν προστίθεται εκ των υστέρων: θέλει νέα εγκατάσταση."
    note "Ο δίσκος ΔΕΝ είναι κρυπτογραφημένος (LUKS). Για πλήρη προστασία σε περίπτωση κλοπής, κάνε νέα εγκατάσταση με επιλεγμένο 'Encrypt the system partition'."
  fi

  local free_gb; free_gb=$(df --output=avail -BG / | tail -1 | tr -dc '0-9')
  (( free_gb >= 5 )) && good "Ελεύθερος χώρος: ${free_gb} GB" || die "Λίγος ελεύθερος χώρος (${free_gb} GB)."
  curl -4 -sI --max-time 15 http://archive.ubuntu.com/ubuntu/ >/dev/null 2>&1 && good "Σύνδεση στο internet OK" || die "Δεν υπάρχει σύνδεση στο internet."

  sudo -v || die "Απαιτείται sudo."
  ( while true; do sudo -n true 2>/dev/null || exit; sleep 50; kill -0 "$MAINPID" 2>/dev/null || exit; done ) &
  KEEP_PID=$!
  mkdir -p "$BKDIR"
  good "Αντίγραφα αρχείων που αλλάζουν: $BKDIR"
  good "Log: $LOG"
}

# ============================== 1) DEBLOAT ==================================
phase_debloat() {
  hdr "1) DEBLOAT"
  info "apt update"
  apt_get update >/dev/null 2>&1 || warn "apt update: προειδοποιήσεις (συνεχίζω)"

  # Προστασία X server πριν αφαιρεθούν τα meta-πακέτα 'xorg' / 'xserver-xorg-video-all'
  sudo apt-mark manual xserver-xorg xserver-xorg-core xserver-xorg-input-libinput xserver-xorg-input-all \
    xserver-xorg-video-vesa xserver-xorg-video-fbdev xinit x11-xserver-utils >/dev/null 2>&1 || true

  # (α) gamemode ΠΡΩΤΑ (όλες οι αρχιτεκτονικές): κρατάει όμηρο το avahi/i386 μέσω εξαρτήσεων
  purge_group "gamemode" 'gamemode*' 'libgamemode*'

  # Firefox: αφαιρείται μόνο αν ΔΕΝ προέρχεται ήδη από το repo της Mozilla (ώστε να μην ξαναεγκαθίσταται σε κάθε τρέξιμο)
  local -a FF_PURGE=(firefox firefox-locale-en)
  if dpkg -s firefox >/dev/null 2>&1 && grep -q "packages.mozilla.org" < <(apt-cache policy firefox 2>/dev/null | awk '/^ \*\*\*/{f=1; next} f && /^ +[0-9]+ +https?:\/\//{print $2; exit}'); then
    FF_PURGE=()
    info "Firefox: ήδη από το repo της Mozilla, δεν αφαιρείται"
  fi

  # (β) Η λίστα εφαρμογών που ζήτησες
  purge_group "Office/Internet/Multimedia/Accessories" \
    clockenstein-calendar clockenstein-clocks clockenstein-daemon clockenstein-notification-agent \
    xfce4-dict thingy simple-scan "${FF_PURGE[@]}" \
    transmission-gtk transmission-common webapp-manager \
    'rhythmbox*' hypnotix celluloid \
    xfce4-appfinder unfold xepub gnome-calculator 'xreader*' 'xviewer*' sticky warpinator \
    'libreoffice*' python3-uno uno-libs-private ure

  # (γ) Υπηρεσίες/πακέτα που δεν χρειάζεσαι
  purge_group "Συστήματος" \
    blueman bluez bluetooth bluez-obexd bluez-cups \
    fprintd libpam-fprintd fingwit thermald \
    xserver-xorg-video-all xserver-xorg-video-amdgpu xserver-xorg-video-ati \
    xserver-xorg-video-intel xserver-xorg-video-nouveau xserver-xorg-video-qxl xserver-xorg-video-radeon \
    mintwelcome nvidia-prime-applet light-locker light-locker-settings xiccd orca \
    cups cups-browsed cups-daemon cups-client cups-bsd cups-core-drivers \
    cups-filters cups-filters-core-drivers cups-ipp-utils cups-ppdc cups-server-common \
    cups-pk-helper system-config-printer system-config-printer-common system-config-printer-udev \
    foomatic-db-compressed-ppds hplip hplip-data 'printer-driver-*' sane-airscan sane-utils \
    brltty xbrlapi avahi-autoipd avahi-utils modemmanager usb-modeswitch usb-modeswitch-data \
    telnet ftp tnftp tcpdump x11-apps xorg-docs-core \
    'compiz*' compizconfig-settings-manager python3-compizconfig compton \
    xed-dbg pix-dbg fonts-noto-cjk \
    samba-common samba-common-bin smbclient cifs-utils \
    yt-dlp flatpak speech-dispatcher speech-dispatcher-audio-plugins speech-dispatcher-espeak-ng \
    python3-speechd espeak-ng-data ecryptfs-utils friendly-recovery \
    pix pix-data drawing catfish onboard onboard-common gucharmap gnome-font-viewer mintbackup

  # (δ) avahi + libnss-mdns + ipp-usb: αν η αφαίρεση δεν είναι καθαρή => mask (δεν τρέχει ποτέ)
  if ! purge_group "avahi/mDNS" avahi-daemon 'avahi-daemon:*' libnss-mdns 'libnss-mdns:*' ipp-usb; then
    warn "avahi: κάνω mask αντί για αφαίρεση"
    sudo systemctl mask --now avahi-daemon.service avahi-daemon.socket >/dev/null 2>&1 || true
  fi

  # (ε) autoremove με δικλείδα
  local ar n
  ar=$(sudo apt-get -s autoremove --purge 2>&1 | awk '/^Purg /{print $2}' | sort -u)
  n=$(grep -c . <<<"$ar")
  if [[ -z "$ar" ]]; then
    info "autoremove: τίποτα"
  elif grep -qE "$CRIT" <<<"$ar" || (( n > 60 )); then
    warn "autoremove: ύποπτη λίστα ($n πακέτα ή κρίσιμα). Δεν τρέχει."
    skip "autoremove (ύποπτη λίστα)"
  else
    info "autoremove: $n πακέτα"
    apt_get autoremove --purge >/dev/null 2>&1 && good "autoremove OK"
  fi
  info "Πακέτα :i386 που έμειναν: $(dpkg -l | awk '/^ii/ && $2 ~ /:i386$/' | wc -l) (ανενεργές βιβλιοθήκες, ακίνδυνες)"
}

# ============================== 2) REPOS ====================================
setup_mozilla_repo() {
  local tmp gh got expected="35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3"
  tmp=$(mktemp -d); gh=$(mktemp -d)
  if ! wget -q https://packages.mozilla.org/apt/repo-signing-key.gpg -O "$tmp/mozilla.asc"; then
    rm -rf "$tmp" "$gh"; skip "Mozilla repo (αποτυχία λήψης key)"; return 1
  fi
  got=$(GNUPGHOME="$gh" gpg --show-keys --with-colons "$tmp/mozilla.asc" 2>/dev/null | awk -F: '/^fpr:/{print $10; exit}')
  if [[ "$got" != "$expected" ]]; then
    warn "Mozilla key: fingerprint ΔΕΝ ταιριάζει (βρέθηκε: ${got:-κανένα})"
    rm -rf "$tmp" "$gh"; skip "Mozilla repo (λάθος fingerprint)"; return 1
  fi
  good "Mozilla key: fingerprint OK"
  sudo install -d -m 0755 /etc/apt/keyrings
  sudo install -m 0644 "$tmp/mozilla.asc" /etc/apt/keyrings/packages.mozilla.org.asc
  echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/packages.mozilla.org.asc] https://packages.mozilla.org/apt mozilla main" \
    | write_file /etc/apt/sources.list.d/mozilla.list
  write_file /etc/apt/preferences.d/mozilla <<'PIN'
Package: firefox*
Pin: origin packages.mozilla.org
Pin-Priority: 1000
PIN
  rm -rf "$tmp" "$gh"
}

setup_chrome_repo() {
  # Γνωστά fingerprints των signing keys της Google (https://www.google.com/linuxrepositories/)
  local known=(
    EB4C1BFD4F042F6DDDCCEC917721F63BD38B4796 3B068FB4789ABE4AEFA3BB491397BC53640DB551
    3E50F6D3EC278FDEB655C8CA6494C6D6997C215E 2F528D36D67B69EDF998D85778BD65473CB3BD13
    8461EFA0E74ABAE010DE66994EB27DB2A3B88B8B A5F483CD733A4EBAEA378B2AE88979FB9B30ACF2
    0F06FF86BEEAF4E71866EE5232EE5355A6BC6E42 0E225917414670F4442C250DFD533C07C264648F
    B8DBE9CCAF2116F84A084BD61D09C015006FEAB8
  )
  local tmp gh fprs f k found unknown=0
  tmp=$(mktemp -d); gh=$(mktemp -d)
  if ! wget -q https://dl.google.com/linux/linux_signing_key.pub -O "$tmp/google.pub"; then
    rm -rf "$tmp" "$gh"; skip "Chrome repo (αποτυχία λήψης key)"; return 1
  fi
  fprs=$(GNUPGHOME="$gh" gpg --show-keys --with-colons "$tmp/google.pub" 2>/dev/null | awk -F: '/^fpr:/{print $10}')
  [[ -n "$fprs" ]] || { rm -rf "$tmp" "$gh"; skip "Chrome repo (το key δεν διαβάστηκε)"; return 1; }
  for f in $fprs; do
    found=0
    for k in "${known[@]}"; do [[ "$f" == "$k" ]] && found=1; done
    (( found == 1 )) || { warn "Chrome key: άγνωστο fingerprint $f"; unknown=1; }
  done
  if (( unknown == 1 )); then
    rm -rf "$tmp" "$gh"
    skip "Chrome repo (άγνωστο fingerprint: ενημέρωσε τη λίστα 'known' αφού το επαληθεύσεις στο google.com/linuxrepositories)"
    return 1
  fi
  good "Chrome key: όλα τα fingerprints είναι γνωστά"
  gpg --dearmor < "$tmp/google.pub" | sudo tee /usr/share/keyrings/google-chrome.gpg >/dev/null
  sudo chmod 0644 /usr/share/keyrings/google-chrome.gpg
  echo "deb [arch=amd64 signed-by=/usr/share/keyrings/google-chrome.gpg] https://dl.google.com/linux/chrome/deb/ stable main" \
    | write_file /etc/apt/sources.list.d/google-chrome.list
  rm -rf "$tmp" "$gh"
}

setup_keepassxc_ppa() {
  # Επίσημο upstream PPA της ομάδας KeePassXC. Αν δεν υπάρχει για τη συγκεκριμένη έκδοση Ubuntu,
  # γίνεται αυτόματα επιστροφή στην έκδοση του Ubuntu archive (universe).
  local expected="D89C66D0E31FEA2874EBD20561922AB60068FCD6"
  local base="https://ppa.launchpadcontent.net/phoerious/keepassxc/ubuntu"
  local tmp gh got
  if ! curl -fsI --max-time 20 "$base/dists/${UBU_CODENAME}/Release" >/dev/null 2>&1; then
    warn "Το PPA του KeePassXC δεν έχει πακέτα για '${UBU_CODENAME}'. Χρησιμοποιείται το Ubuntu archive."
    KEEPASSXC_SOURCE="ubuntu"
    note "KeePassXC: το upstream PPA δεν είχε πακέτα για '${UBU_CODENAME}', οπότε μπήκε η έκδοση του Ubuntu archive (universe, παλαιότερη)."
    return 0
  fi
  tmp=$(mktemp -d); gh=$(mktemp -d)
  if ! curl -fsSL --max-time 30 "https://keyserver.ubuntu.com/pks/lookup?op=get&search=0x${expected}" -o "$tmp/kp.asc"; then
    rm -rf "$tmp" "$gh"; warn "KeePassXC PPA: αποτυχία λήψης key"; KEEPASSXC_SOURCE="ubuntu"
    note "KeePassXC: αποτυχία λήψης του key του PPA, μπήκε η έκδοση του Ubuntu archive."
    return 0
  fi
  got=$(GNUPGHOME="$gh" gpg --show-keys --with-colons "$tmp/kp.asc" 2>/dev/null | awk -F: '/^fpr:/{print $10; exit}')
  if [[ "$got" != "$expected" ]]; then
    warn "KeePassXC PPA key: το fingerprint ΔΕΝ ταιριάζει (βρέθηκε: ${got:-κανένα})"
    rm -rf "$tmp" "$gh"; KEEPASSXC_SOURCE="ubuntu"
    skip "KeePassXC PPA (λάθος fingerprint, μπήκε το Ubuntu archive)"
    return 1
  fi
  good "KeePassXC PPA key: fingerprint OK"
  gpg --dearmor < "$tmp/kp.asc" | sudo tee /usr/share/keyrings/keepassxc-ppa.gpg >/dev/null
  sudo chmod 0644 /usr/share/keyrings/keepassxc-ppa.gpg
  echo "deb [arch=amd64 signed-by=/usr/share/keyrings/keepassxc-ppa.gpg] ${base} ${UBU_CODENAME} main" \
    | write_file /etc/apt/sources.list.d/keepassxc-ppa.list
  # Το PPA επηρεάζει ΜΟΝΟ το keepassxc: για όλα τα άλλα πακέτα έχει χαμηλή προτεραιότητα
  write_file /etc/apt/preferences.d/keepassxc-ppa <<'PIN'
Package: *
Pin: release o=LP-PPA-phoerious-keepassxc
Pin-Priority: 100

Package: keepassxc*
Pin: release o=LP-PPA-phoerious-keepassxc
Pin-Priority: 600
PIN
  rm -rf "$tmp" "$gh"
}

third_party_patterns() {
  # Για κάθε εφαρμογή που ενημερώνεται από εξωτερικό repo, διαβάζει από τα Release αρχεία
  # του apt τα πραγματικά Origin/Suite και φτιάχνει patterns για το unattended-upgrades.
  local p url host prefix f o s extra
  for p in firefox google-chrome-stable thunderbird keepassxc; do
    dpkg -s "$p" >/dev/null 2>&1 || continue
    url=$(apt-cache policy "$p" 2>/dev/null | awk '/^ \*\*\*/{f=1; next} f && /^ +[0-9]+ +https?:\/\//{print $2; exit}')
    [[ -n "$url" ]] || continue
    url=${url%/}
    host=${url#*://}; host=${host%%/*}
    case "$host" in *ubuntu.com) continue ;; esac
    extra=""
    if [[ "$host" == "packages.linuxmint.com" ]]; then
      if [[ "$AUTO_UPDATE_MINT_REPO" == "yes" ]]; then
        extra=""
      elif [[ "$AUTO_UPDATE_MINT_UPSTREAM" == "yes" ]]; then
        extra=",component=upstream"
      else
        continue
      fi
    fi
    prefix=${url#*://}; prefix=${prefix//\//_}_dists_
    for f in /var/lib/apt/lists/"${prefix}"*InRelease /var/lib/apt/lists/"${prefix}"*_Release; do
      [[ -f "$f" ]] || continue
      o=$(sed -n 's/^Origin: *//p' "$f" | head -1)
      s=$(sed -n 's/^Suite: *//p' "$f" | head -1)
      if [[ -n "$o" && -n "$s" ]]; then printf 'origin=%s,archive=%s%s\n' "$o" "$s" "$extra"; fi
    done
  done | sort -u
}

phase_repos() {
  hdr "2) REPOS (Mozilla, Chrome, KeePassXC) + μπλοκάρισμα snap/flatpak"
  write_file /etc/apt/preferences.d/no-snap-flatpak.pref <<'PIN'
Package: snapd
Pin: release a=*
Pin-Priority: -1

Package: flatpak
Pin: release a=*
Pin-Priority: -1
PIN
  good "snapd και flatpak μπλοκαρισμένα μόνιμα"
  setup_mozilla_repo
  setup_chrome_repo
  [[ "$KEEPASSXC_SOURCE" == "ppa" ]] && setup_keepassxc_ppa
  apt_get update >/dev/null 2>&1 || warn "apt update: προειδοποιήσεις"
  local cand; cand=$(apt-cache policy firefox | awk '/Candidate:/{print $2}')
  if [[ "$cand" == *snap* || -z "$cand" || "$cand" == "(none)" ]]; then
    warn "Το Candidate του Firefox είναι '${cand:-κενό}' (όχι από Mozilla)"
    skip "Firefox από Mozilla (το Candidate δεν είναι .deb της Mozilla)"
  else
    good "Firefox Candidate: $cand"
  fi
}

# ============================== 3) UPDATE / UPGRADE =========================
phase_upgrade() {
  hdr "3) UPDATE / FULL-UPGRADE"
  local out rem
  out=$(sudo apt-get -s full-upgrade 2>&1)
  rem=$(grep -E '^(Remv|Purg) ' <<<"$out" || true)
  info "Πακέτα προς αναβάθμιση: $(grep -c '^Inst' <<<"$out")"
  if [[ -n "$rem" ]]; then
    warn "Το full-upgrade θα αφαιρούσε πακέτα:"; sed 's/^/        /' <<<"$rem"
    skip "full-upgrade (θα αφαιρούσε πακέτα)"
    return 1
  fi
  if apt_get full-upgrade >/dev/null 2>&1; then good "full-upgrade ολοκληρώθηκε"; else skip "full-upgrade (αποτυχία apt)"; fi
}

# ============================== 4) ΕΦΑΡΜΟΓΕΣ ================================
phase_apps() {
  hdr "4) ΕΦΑΡΜΟΓΕΣ"
  install_group "Browsers" firefox firefox-l10n-el google-chrome-stable
  install_group "Codecs" ffmpeg gstreamer1.0-plugins-base gstreamer1.0-plugins-good \
    gstreamer1.0-plugins-bad gstreamer1.0-plugins-ugly gstreamer1.0-libav
  install_group "VLC" vlc
  install_group "Flameshot" flameshot
  install_group "Fonts" fonts-inter fonts-jetbrains-mono && fc-cache -f >/dev/null 2>&1
  command -v rclone >/dev/null 2>&1 && info "rclone: ήδη εγκατεστημένο" || install_group "rclone" rclone
  install_group "QEMU/KVM" qemu-system-x86 qemu-utils libvirt-daemon-system libvirt-clients virtinst \
    virt-manager ovmf swtpm swtpm-tools
  install_group "Εργαλεία ασφαλείας" needrestart debsums lynis ufw unattended-upgrades nftables
  install_group "SMART (υγεία δίσκου)" smartmontools
  case "$KEEPASSXC_SOURCE" in
    ppa|ubuntu) install_group "KeePassXC" keepassxc
                info "KeePassXC Candidate: $(apt-cache policy keepassxc | awk '/Candidate:/{print $2}')" ;;
    *) info "KeePassXC: παραλείπεται (KEEPASSXC_SOURCE=$KEEPASSXC_SOURCE)" ;;
  esac
  if [[ "$INSTALL_RISTRETTO" == "yes" ]]; then install_group "Ristretto" ristretto; fi
  # Εξαρτήσεις του δικού σου zip_selected.sh (zip, xenity/zenity, notify-send) + πλήρης αποσυμπίεση (.zip, .7z, .rar)
  install_group "Εξαρτήσεις zip_selected.sh" zip unzip xenity zenity libnotify-bin
  install_group "Αρχειοθέτηση (xarchiver)" xarchiver thunar-archive-plugin 7zip unrar

  if grep -q '^vendor_id.*GenuineIntel' /proc/cpuinfo; then
    install_group "Intel microcode" intel-microcode
  fi
  if [[ "$INSTALL_SCREENSAVER" == "yes" ]]; then install_group "Κλείδωμα οθόνης" xfce4-screensaver; fi
  if (( ${#EXTRA_PACKAGES[@]} )); then install_group "Extra" "${EXTRA_PACKAGES[@]}"; fi

  # Ομάδες για virtualization
  local g
  for g in libvirt kvm; do
    getent group "$g" >/dev/null && sudo adduser "$USER" "$g" >/dev/null 2>&1 && info "ο χρήστης $USER μπήκε στο group $g (ισχύει μετά από logout/login)"
  done
  sudo systemctl enable --now libvirtd.service >/dev/null 2>&1 || true
  [[ "$VM_ISOLATION" == "yes" ]] && setup_vm_networks
  [[ -e /dev/kvm ]] && good "/dev/kvm υπάρχει" || warn "/dev/kvm δεν υπάρχει (ενεργοποίησε VT-x στο BIOS)"
  sudo systemctl enable --now fstrim.timer >/dev/null 2>&1 || true

  # Chrome: χωρίς ερώτηση keyring password (--password-store=basic) μέσω δικού σου launcher
  local src=/usr/share/applications/google-chrome.desktop dst="$HOME/.local/share/applications/google-chrome.desktop"
  if [[ -f "$src" ]]; then
    mkdir -p "$(dirname "$dst")"
    [[ -f "$dst" ]] && cp -a "$dst" "$dst.bak-$TS"
    cp "$src" "$dst"
    sed -i -E 's#^(Exec=/usr/bin/google-chrome-stable)#\1 --password-store=basic#' "$dst"
    update-desktop-database "$HOME/.local/share/applications" 2>/dev/null || true
    good "Chrome launcher με --password-store=basic"
    # Το πακέτο του Chrome ξαναγράφει το repo καθημερινά (cron). Το σταματάμε:
    echo 'repo_add_once="true"' | write_file /etc/default/google-chrome
    # Αν το Chrome έφτιαξε δικό του source, αφαιρούμε το δικό μας για να μην υπάρχουν διπλά
    if [[ -f /etc/apt/sources.list.d/google-chrome.sources && -f /etc/apt/sources.list.d/google-chrome.list ]]; then
      sudo rm -f /etc/apt/sources.list.d/google-chrome.list
      info "αφαιρέθηκε διπλό source του Chrome"
    fi
  fi
}

setup_vm_networks() {
  command -v virsh >/dev/null 2>&1 || { skip "δίκτυα VMs (λείπει το virsh)"; return 1; }
  # Το κοινό 'default' (virbr0) κλείνει: εκεί τα VMs βλέπουν το ένα το άλλο
  sudo virsh net-destroy default >/dev/null 2>&1 || true
  sudo virsh net-autostart default --disable >/dev/null 2>&1 || true

  local i=0 n name net xml
  for n in "${VM_NETS[@]}"; do
    i=$((i+1)); name="vm-$n"; net="192.168.$((100+i))"
    if ! sudo virsh net-info "$name" >/dev/null 2>&1; then
      if ip -4 route | grep -qF "$net."; then skip "δίκτυο $name (το $net.0/24 χρησιμοποιείται ήδη)"; continue; fi
      xml=$(mktemp)
      cat > "$xml" <<XML
<network>
  <name>$name</name>
  <forward mode='nat'/>
  <bridge name='virbr$i' stp='on' delay='0'/>
  <ip address='$net.1' netmask='255.255.255.0'>
    <dhcp><range start='$net.10' end='$net.50'/></dhcp>
  </ip>
</network>
XML
      sudo virsh net-define "$xml" >/dev/null 2>&1 || { rm -f "$xml"; skip "δίκτυο $name (net-define)"; continue; }
      rm -f "$xml"
    fi
    sudo virsh net-autostart "$name" >/dev/null 2>&1
    sudo virsh net-start "$name" >/dev/null 2>&1
    if grep -qE 'Active: +yes' < <(sudo virsh net-info "$name" 2>/dev/null); then
      good "δίκτυο $name (virbr$i, $net.0/24)"
    else
      skip "δίκτυο $name (δεν ξεκίνησε)"
    fi
  done
  note "VMs: στο virt-manager δώσε σε ΚΑΘΕ VM δικό του δίκτυο (vm-...) με Device model: virtio. Δύο VMs στο ίδιο δίκτυο βλέπουν το ένα το άλλο."
}

setup_vmguard() {
  command -v nft >/dev/null 2>&1 || { skip "vmguard (λείπει το nftables)"; return 1; }
  # ΠΟΤΕ nftables.service δίπλα στο UFW: το /etc/nftables.conf κάνει flush ruleset
  sudo systemctl disable nftables.service >/dev/null 2>&1 || true
  write_file /etc/nftables.d/vmguard.nft <<'NFT'
table inet vmguard
delete table inet vmguard

table inet vmguard {
  set private4 {
    type ipv4_addr
    flags interval
    elements = { 10.0.0.0/8, 100.64.0.0/10, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16 }
  }

  chain input {
    type filter hook input priority -10; policy accept;
    iifname "virbr*" ct state established,related accept
    iifname "virbr*" meta nfproto ipv4 udp dport { 53, 67 } accept
    iifname "virbr*" meta nfproto ipv4 tcp dport 53 accept
    iifname "virbr*" drop
  }

  chain forward {
    type filter hook forward priority -10; policy accept;
    iifname "virbr*" meta nfproto ipv6 drop
    iifname "virbr*" oifname "virbr*" drop
    iifname "virbr*" ip daddr @private4 drop
  }
}
NFT
  # Φορτώνει ΠΡΙΝ από το δίκτυο και το libvirt
  write_file /etc/systemd/system/vmguard.service <<'UNIT'
[Unit]
Description=VM network isolation (vmguard)
DefaultDependencies=no
Wants=network-pre.target
After=local-fs.target
Before=network-pre.target libvirtd.service shutdown.target
Conflicts=shutdown.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/nft -f /etc/nftables.d/vmguard.nft
ExecStop=/usr/sbin/nft delete table inet vmguard

[Install]
WantedBy=sysinit.target
UNIT
  # Αν δεν φορτώσει το vmguard, δεν ξεκινά ούτε το libvirt
  write_file /etc/systemd/system/libvirtd.service.d/10-vmguard.conf <<'UNIT'
[Unit]
Requires=vmguard.service
After=vmguard.service
UNIT
  sudo systemctl daemon-reload
  sudo systemctl enable vmguard.service >/dev/null 2>&1
  sudo systemctl restart vmguard.service >/dev/null 2>&1
  if sudo nft list table inet vmguard >/dev/null 2>&1; then good "vmguard ενεργό"; else skip "vmguard (δεν φόρτωσε)"; return 1; fi
}

setup_upgrade_button() {
  write_file /usr/local/sbin/safe-full-upgrade <<'SCRIPT'
#!/bin/bash
set -u
export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C.UTF-8 DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l
exec 9>/run/safe-full-upgrade.lock
flock -n 9 || { echo "Τρέχει ήδη."; exit 1; }
notify() {
  local s u
  for s in /run/user/[0-9]*/bus; do
    [[ -S "$s" ]] || continue
    u=${s#/run/user/}; u=${u%/bus}
    runuser -u "$(id -nu "$u")" -- env DBUS_SESSION_BUS_ADDRESS="unix:path=$s" notify-send -u critical "System Full Upgrade" "$1" 2>/dev/null
  done
}
trap 'rc=$?; (( rc )) && notify "Απέτυχε. Δες: journalctl -u safe-full-upgrade"' EXIT
A=(-o DPkg::Lock::Timeout=120 -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)
apt-get "${A[@]}" update || { echo "Αποτυχία apt update."; exit 1; }
sim=$(apt-get -s full-upgrade) || { echo "Αποτυχία προσομοίωσης."; exit 1; }
rem=$(grep -E '^(Remv|Purg) ' <<<"$sim")
if [[ -n "$rem" ]]; then
  echo "ΔΙΑΚΟΠΗ: το upgrade θα αφαιρούσε πακέτα:"; echo "$rem"; exit 1
fi
if grep -q '^Inst ' <<<"$sim" && command -v timeshift >/dev/null; then
  timeshift --create --scripted --tags M --comments "πριν το full upgrade" || { echo "ΔΙΑΚΟΠΗ: απέτυχε το snapshot."; exit 1; }
fi
systemd-inhibit --what=shutdown:sleep --why="Αναβάθμιση συστήματος" apt-get -y "${A[@]}" full-upgrade 9>&- || { echo "Αποτυχία upgrade."; exit 1; }
echo "Ολοκληρώθηκε."
[[ -f /var/run/reboot-required ]] && { echo "Χρειάζεται reboot."; notify "Ολοκληρώθηκε. Χρειάζεται reboot."; }
exit 0
SCRIPT
  sudo chown root:root /usr/local/sbin/safe-full-upgrade
  sudo chmod 0755 /usr/local/sbin/safe-full-upgrade
  local tmp; tmp=$(mktemp)
  printf '%s ALL=(root) NOPASSWD: /usr/local/sbin/safe-full-upgrade ""\n' "$USER" > "$tmp"
  if sudo visudo -cf "$tmp" >/dev/null 2>&1; then
    sudo install -o root -g root -m 0440 "$tmp" /etc/sudoers.d/safe-full-upgrade
  else
    rm -f "$tmp"; skip "κουμπί full upgrade (ο κανόνας sudoers απορρίφθηκε)"; return 1
  fi
  rm -f "$tmp"
  mkdir -p "$HOME/.local/share/applications"
  cat > "$HOME/.local/share/applications/safe-full-upgrade.desktop" <<'DESK'
[Desktop Entry]
Type=Application
Name=System Full Upgrade
Icon=system-software-update
Exec=xfce4-terminal -x bash -c "sudo /usr/local/sbin/safe-full-upgrade && sleep 5 || read -r -p 'Πάτα Enter για κλείσιμο...'"
Categories=System;
Terminal=false
DESK
  update-desktop-database "$HOME/.local/share/applications" 2>/dev/null || true
  good "εικονίδιο System Full Upgrade"
}

setup_timeshift() {
  command -v timeshift >/dev/null 2>&1 || install_group "Timeshift" timeshift || return 1
  local uuid fs src parent="" old=""
  uuid=$(findmnt -no UUID /); fs=$(findmnt -no FSTYPE /); src=$(findmnt -no SOURCE /)
  [[ -n "$uuid" && "$fs" == "ext4" ]] || { skip "Timeshift (το / δεν είναι ext4, ρύθμισέ το από το GUI)"; return 1; }
  [[ "$src" == /dev/mapper/* ]] && parent=$(sudo lsblk -nrso UUID,FSTYPE "$src" | awk '$2=="crypto_LUKS"{print $1; exit}')
  [[ -f /etc/timeshift/timeshift.json ]] && old=$(sudo python3 -c 'import json;print(json.load(open("/etc/timeshift/timeshift.json")).get("backup_device_uuid",""))' 2>/dev/null)
  if [[ -n "$old" && "$old" != "$uuid" ]]; then
    note "Timeshift: είναι ήδη ρυθμισμένο σε άλλο δίσκο, δεν το άλλαξα. Έλεγξε από το GUI ότι εξαιρείται το /var/lib/libvirt/images/**"
  else
    write_json /etc/timeshift/timeshift.json <<JSON
{
  "backup_device_uuid": "$uuid",
  "parent_device_uuid": "$parent",
  "do_first_run": "false",
  "btrfs_mode": "false",
  "include_btrfs_home_for_backup": "false",
  "include_btrfs_home_for_restore": "false",
  "stop_cron_emails": "true",
  "schedule_monthly": "true",
  "schedule_weekly": "true",
  "schedule_daily": "false",
  "schedule_hourly": "false",
  "schedule_boot": "false",
  "count_monthly": "2",
  "count_weekly": "2",
  "count_daily": "5",
  "count_hourly": "6",
  "count_boot": "5",
  "exclude": [ "/var/lib/libvirt/images/**" ],
  "exclude-apps": []
}
JSON
  fi
  write_file /etc/cron.d/timeshift-hourly <<'CRON'
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
MAILTO=""

0 * * * * root timeshift --check --scripted
CRON
  sudo chmod 644 /etc/cron.d/timeshift-hourly
  good "Timeshift ρυθμίστηκε"
  note "Timeshift: τα snapshots είναι στον ΙΔΙΟ δίσκο. Δεν αντικαθιστούν backup των αρχείων σου και των VMs σε εξωτερικό δίσκο."
}

setup_monthly_upgrade() {
  [[ -x /usr/local/sbin/safe-full-upgrade ]] || { skip "μηνιαίο upgrade (λείπει το safe-full-upgrade)"; return 1; }
  write_file /etc/systemd/system/safe-full-upgrade.service <<'UNIT'
[Unit]
Description=Monthly full upgrade
Wants=network-online.target
After=network-online.target
StartLimitIntervalSec=1d
StartLimitBurst=3

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/safe-full-upgrade
Nice=10
IOSchedulingClass=idle
Restart=on-failure
RestartSec=1h
TimeoutStartSec=infinity
UNIT
  write_file /etc/systemd/system/safe-full-upgrade.timer <<'UNIT'
[Unit]
Description=Monthly full upgrade timer

[Timer]
OnCalendar=monthly
Persistent=true
RandomizedDelaySec=15m

[Install]
WantedBy=timers.target
UNIT
  sudo systemctl daemon-reload
  if sudo systemctl enable --now safe-full-upgrade.timer >/dev/null 2>&1; then good "μηνιαίο full upgrade ενεργό"; else skip "μηνιαίο full upgrade (timer)"; fi
}

# ============================== 5) NVIDIA ===================================
phase_nvidia() {
  hdr "5) NVIDIA DRIVER"
  local has_nv=0 d cls
  for d in /sys/bus/pci/devices/*; do
    cls=$(cat "$d/class" 2>/dev/null || true)
    if [[ "$(cat "$d/vendor" 2>/dev/null || true)" == "0x10de" && "$cls" == 0x03* ]]; then has_nv=1; fi
  done
  if (( has_nv == 0 )); then info "Δεν βρέθηκε κάρτα NVIDIA. Παράλειψη."; return 0; fi
  good "Βρέθηκε κάρτα NVIDIA"
  command -v ubuntu-drivers >/dev/null 2>&1 || { skip "NVIDIA driver (λείπει το ubuntu-drivers)"; return 1; }
  info "Διαθέσιμοι drivers:"; sudo ubuntu-drivers list 2>&1 | sed 's/^/        /' || true

  local out
  if ! out=$(sudo env DEBIAN_FRONTEND=noninteractive ubuntu-drivers install 2>&1); then
    warn "ubuntu-drivers install: αποτυχία, δοκιμάζω autoinstall"
    out=$(sudo env DEBIAN_FRONTEND=noninteractive ubuntu-drivers autoinstall 2>&1) || true
  fi
  tail -5 <<<"$out" | sed 's/^/        /'

  local nvpk; nvpk=$(dpkg -l | awk '/^ii/ && $2 ~ /^(nvidia-driver|linux-modules-nvidia)/{print $2}')
  if [[ -z "$nvpk" ]]; then skip "NVIDIA driver (δεν εγκαταστάθηκε κανένα πακέτο driver)"; return 1; fi
  good "Εγκαταστάθηκαν: $(tr '\n' ' ' <<<"$nvpk")"
  # Το nvidia-prime-applet είναι άχρηστο σε desktop με μία κάρτα
  purge_group "nvidia-prime-applet" nvidia-prime-applet

  # Secure Boot: είναι το module υπογεγραμμένο από την Canonical (τότε δεν χρειάζεται MOK);
  local sb=0 kver signer fname
  mokutil --sb-state 2>&1 | grep -qi 'SecureBoot enabled' && sb=1
  kver=$(find /lib/modules -mindepth 1 -maxdepth 1 -printf '%f\n' | sort -V | tail -1)
  signer=$(modinfo -k "$kver" -F signer nvidia 2>/dev/null | head -1)
  fname=$(modinfo -k "$kver" -F filename nvidia 2>/dev/null | head -1)
  info "Kernel: $kver | module: ${fname:-δεν βρέθηκε} | signer: ${signer:-άγνωστος}"

  if (( sb == 0 )); then
    good "Secure Boot κλειστό: ο driver φορτώνεται χωρίς MOK"
  elif [[ "$signer" == *Canonical* ]]; then
    good "Secure Boot ενεργό και το module είναι υπογεγραμμένο από την Canonical: δεν χρειάζεται MOK"
  else
    warn "Secure Boot ενεργό και το module ΔΕΝ είναι υπογεγραμμένο από την Canonical (πιθανόν DKMS)"
    local key=/var/lib/shim-signed/mok/MOK.der
    if [[ ! -f "$key" ]]; then sudo update-secureboot-policy --new-key >/dev/null 2>&1 || true; fi
    if [[ -f "$key" ]] && ! sudo mokutil --test-key "$key" 2>&1 | grep -qi 'already enrolled'; then
      local pw hash hf
      pw=$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom 2>/dev/null | head -c 10 || true)
      hash=$(sudo mokutil --generate-hash="$pw" 2>/dev/null || true)
      hf=$(mktemp); printf '%s\n' "$hash" > "$hf"
      if [[ -n "$hash" ]] && sudo mokutil --import "$key" --hash-file "$hf" >/dev/null 2>&1; then
        ( umask 077; printf 'Κωδικός MOK enrollment: %s\n' "$pw" > "$HOME/NVIDIA-MOK-PASSWORD.txt" )
        good "Το MOK key είναι έτοιμο για enrollment"
        note "NVIDIA + Secure Boot: στο ΕΠΟΜΕΝΟ reboot θα εμφανιστεί μπλε οθόνη 'MOK management': Enroll MOK → Continue → Yes → κωδικός: $pw → Reboot. (Ο κωδικός είναι και στο ~/NVIDIA-MOK-PASSWORD.txt)"
      else
        warn "Αποτυχία αυτόματου mokutil import"
        note "NVIDIA + Secure Boot: τρέξε χειροκίνητα  sudo mokutil --import $key  (βάλε κωδικό), κάνε reboot και ολοκλήρωσε το Enroll MOK στη μπλε οθόνη."
      fi
      rm -f "$hf"
    elif [[ ! -f "$key" ]]; then
      note "NVIDIA + Secure Boot: δεν βρέθηκε MOK key. Τρέξε  sudo update-secureboot-policy --new-key  και μετά  sudo mokutil --import /var/lib/shim-signed/mok/MOK.der"
    else
      good "Το MOK key είναι ήδη enrolled"
    fi
  fi
  note "NVIDIA: μετά το reboot έλεγξε με  nvidia-smi  ότι φορτώθηκε ο driver. Αν δεν φορτώσει, το σύστημα πέφτει σε βασική οθόνη (framebuffer) και δουλεύει, αλλά χωρίς επιτάχυνση."
}

# ============================== 6) PRIVACY ==================================
phase_privacy() {
  hdr "6) PRIVACY"
  # NetworkManager: χωρίς connectivity check
  write_file /etc/NetworkManager/conf.d/99-no-connectivity-check.conf <<'CONF'
[connectivity]
enabled=false
CONF
  sudo nmcli general reload conf >/dev/null 2>&1 || sudo systemctl reload NetworkManager >/dev/null 2>&1 || true
  good "NetworkManager connectivity check κλειστό"

  # Ubuntu news / ESM / motd
  local u
  for u in motd-news.timer apt-news.service esm-cache.service ua-timer.timer whoopsie.service; do
    if systemctl list-unit-files "$u" --no-legend 2>/dev/null | grep -q "^$u"; then
      sudo systemctl disable --now "$u" >/dev/null 2>&1 && info "απενεργοποιήθηκε: $u"
    fi
  done
  [[ -f /etc/default/motd-news ]] && { bkp /etc/default/motd-news; sudo sed -i 's/^ENABLED=.*/ENABLED=0/' /etc/default/motd-news; }
  command -v pro >/dev/null 2>&1 && sudo pro config set apt_news=false >/dev/null 2>&1
  if dpkg -s apport >/dev/null 2>&1 && [[ -f /etc/default/apport ]]; then
    bkp /etc/default/apport; sudo sed -i 's/^enabled=.*/enabled=0/' /etc/default/apport; info "apport κλειστό"
  fi

  # Πακέτα τηλεμετρίας
  purge_group "Τηλεμετρία" popularity-contest whoopsie whoopsie-preferences ubuntu-report ubuntu-insights

  # Policies browsers
  if command -v firefox >/dev/null 2>&1; then
    write_json /etc/firefox/policies/policies.json <<'JSON'
{
  "policies": {
    "DisableTelemetry": true,
    "DisableFirefoxStudies": true,
    "DisablePocket": true,
    "DisableAppUpdate": true,
    "CaptivePortal": false,
    "FirefoxHome": { "SponsoredTopSites": false, "SponsoredPocket": false, "Pocket": false },
    "FirefoxSuggest": { "WebSuggestions": false, "SponsoredSuggestions": false, "ImproveSuggest": false }
  }
}
JSON
  fi
  if command -v google-chrome >/dev/null 2>&1; then
    write_json /etc/opt/chrome/policies/managed/privacy.json <<'JSON'
{
  "MetricsReportingEnabled": false,
  "UrlKeyedAnonymizedDataCollectionEnabled": false,
  "FeedbackSurveysEnabled": false,
  "PromotionalTabsEnabled": false,
  "BackgroundModeEnabled": false,
  "SpellCheckServiceEnabled": false
}
JSON
  fi
  if command -v thunderbird >/dev/null 2>&1; then
    local tb='{ "policies": { "DisableTelemetry": true, "DisableAppUpdate": true } }'
    printf '%s\n' "$tb" | write_json /etc/thunderbird/policies/policies.json
    [[ -d /usr/lib/thunderbird ]] && printf '%s\n' "$tb" | write_json /usr/lib/thunderbird/distribution/policies.json
    note "Thunderbird: επιβεβαίωσε στο about:policies ότι τα policies είναι Active (δεν έχει επαληθευτεί σε όλες τις διαδρομές)."
  fi

  # IPv6 (το loopback ::1 μένει)
  if [[ "$DISABLE_IPV6" == "yes" ]]; then
    write_file /etc/sysctl.d/98-disable-ipv6.conf <<'CONF'
net.ipv6.conf.all.disable_ipv6 = 1
net.ipv6.conf.default.disable_ipv6 = 1
net.ipv6.conf.lo.disable_ipv6 = 0
CONF
    sudo sysctl -p /etc/sysctl.d/98-disable-ipv6.conf >/dev/null 2>&1
    # ΜΟΝΟ ethernet και wifi. ΠΟΤΕ γέφυρες/εικονικές διεπαφές (π.χ. virbr0 του libvirt): αν το nmcli
    # "τροποποιήσει" ένα εξωτερικό connection, το κάνει μόνιμο προφίλ που το NetworkManager ενεργοποιεί
    # στο boot, συγκρούεται με το libvirt και καθυστερεί το NetworkManager-wait-online.
    local line name ctype
    while IFS= read -r line; do
      [[ -z "$line" ]] && continue
      ctype=${line##*:}
      name=${line%:*}; name=${name//\\:/:}
      case "$ctype" in
        802-3-ethernet|ethernet|802-11-wireless|wifi)
          sudo nmcli connection modify "$name" ipv6.method disabled >/dev/null 2>&1 && info "NM '$name' ($ctype): ipv6 disabled" ;;
        *) info "NM '$name' ($ctype): παραλείπεται (δεν είναι ethernet/wifi)" ;;
      esac
    done < <(nmcli -t -f NAME,TYPE connection show 2>/dev/null)
    good "IPv6 κλειστό (εκτός loopback)"
    note "IPv6: νέες συνδέσεις (π.χ. νέο WiFi) έχουν IPv6 'auto' μέχρι να το βάλεις Disabled στο NetworkManager (το sysctl όμως το κρατά κλειστό)."
  fi
  [[ "$DISABLE_FWUPD_REFRESH" == "yes" ]] && sudo systemctl disable --now fwupd-refresh.timer >/dev/null 2>&1

  # openvpn, sysstat. (ΠΡΟΣΟΧΗ: το NetworkManager-wait-online ΜΕΝΕΙ ενεργό: units με After=network-online.target, όπως το backup σου, το χρειάζονται)
  for u in openvpn.service sysstat.service; do
    if systemctl list-unit-files "$u" --no-legend 2>/dev/null | grep -q "^$u"; then
      sudo systemctl disable --now "$u" >/dev/null 2>&1 && info "απενεργοποιήθηκε: $u"
    fi
  done

  # Autostart: απόκρυψη
  local AUTO="$HOME/.config/autostart" f b pat
  mkdir -p "$AUTO"
  for pat in "Update Manager" "System Reports" "AT-SPI D-Bus Bus" "User folders update"; do
    for f in /etc/xdg/autostart/*.desktop; do
      [[ -e "$f" ]] || continue
      if grep -qE "^Name=($pat)" "$f"; then
        b=$(basename "$f")
        printf '[Desktop Entry]\nType=Application\nName=%s\nHidden=true\nX-GNOME-Autostart-enabled=false\n' \
          "$(grep -m1 '^Name=' "$f" | cut -d= -f2-)" > "$AUTO/$b"
        info "κρύφτηκε από autostart: $b"
      fi
    done
  done
  # Κρύψιμο του 'Install Multimedia Codecs' από το μενού
  local APPS="$HOME/.local/share/applications"
  mkdir -p "$APPS"
  for f in /usr/share/applications/*.desktop; do
    if grep -qE '^Name=Install Multimedia Codecs' "$f" 2>/dev/null; then
      b=$(basename "$f")
      printf '[Desktop Entry]\nType=Application\nName=Install Multimedia Codecs\nHidden=true\nNoDisplay=true\n' > "$APPS/$b"
      info "κρύφτηκε από το μενού: $b"
    fi
  done
  update-desktop-database "$APPS" 2>/dev/null || true
}

# ============================== 7) HARDENING ================================
phase_hardening() {
  hdr "7) HARDENING"
  write_file /etc/sysctl.d/99-hardening.conf <<'CONF'
# --- Kernel ---
kernel.kptr_restrict = 2
kernel.dmesg_restrict = 1
kernel.unprivileged_bpf_disabled = 1
net.core.bpf_jit_harden = 2
kernel.kexec_load_disabled = 1
kernel.sysrq = 176
kernel.yama.ptrace_scope = 1
kernel.perf_event_paranoid = 3
dev.tty.ldisc_autoload = 0
fs.suid_dumpable = 0
fs.protected_hardlinks = 1
fs.protected_symlinks = 1
fs.protected_fifos = 2
fs.protected_regular = 2

# --- Δίκτυο ---
net.ipv4.tcp_syncookies = 1
net.ipv4.tcp_rfc1337 = 1
net.ipv4.conf.all.rp_filter = 2
net.ipv4.conf.default.rp_filter = 2
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv4.conf.all.secure_redirects = 0
net.ipv4.conf.default.secure_redirects = 0
net.ipv6.conf.all.accept_redirects = 0
net.ipv6.conf.default.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.default.send_redirects = 0
net.ipv4.conf.all.accept_source_route = 0
net.ipv4.conf.default.accept_source_route = 0
net.ipv6.conf.all.accept_source_route = 0
net.ipv6.conf.default.accept_source_route = 0
net.ipv4.conf.all.log_martians = 1
net.ipv4.conf.default.log_martians = 1
net.ipv4.icmp_echo_ignore_broadcasts = 1
net.ipv4.icmp_ignore_bogus_error_responses = 1
CONF
  # Το UFW έχει δικό του sysctl.conf που ξαναγράφει το log_martians σε 0
  if [[ -f /etc/ufw/sysctl.conf ]]; then
    bkp /etc/ufw/sysctl.conf
    sudo sed -i -E 's#^(net/ipv4/conf/(all|default)/log_martians)=0#\1=1#' /etc/ufw/sysctl.conf
  fi
  sudo sysctl --system >/dev/null 2>&1 && good "sysctl εφαρμόστηκαν"

  write_file /etc/modprobe.d/99-hardening-blacklist.conf <<'CONF'
install dccp /bin/false
install sctp /bin/false
install rds /bin/false
install tipc /bin/false
install cramfs /bin/false
install freevxfs /bin/false
install jffs2 /bin/false
CONF
  write_file /etc/systemd/coredump.conf.d/99-disable.conf <<'CONF'
[Coredump]
Storage=none
ProcessSizeMax=0
CONF
  echo '* hard core 0' | write_file /etc/security/limits.d/99-no-core.conf
  good "modules/core dumps"

  # UFW
  sudo ufw default deny incoming >/dev/null
  sudo ufw default allow outgoing >/dev/null
  sudo ufw logging low >/dev/null
  if dpkg -s openssh-server >/dev/null 2>&1; then sudo ufw limit 22/tcp >/dev/null; fi
  # Παλιοί πλατιοί κανόνες του virbr0 (από προηγούμενη εκτέλεση) αφαιρούνται
  sudo ufw delete allow in on virbr0 >/dev/null 2>&1 || true
  sudo ufw route delete allow in on virbr0 >/dev/null 2>&1 || true
  sudo ufw route delete allow out on virbr0 >/dev/null 2>&1 || true
  # Οι κανόνες UFW μπαίνουν ΜΟΝΟ αν φορτώσει το vmguard
  if [[ "$VM_ISOLATION" == "yes" ]] && dpkg -s libvirt-daemon-system >/dev/null 2>&1 && setup_vmguard; then
    local i
    for (( i=1; i<=${#VM_NETS[@]}; i++ )); do
      sudo ufw allow in on "virbr$i" to any port 53 >/dev/null
      sudo ufw allow in on "virbr$i" to any port 67 proto udp >/dev/null
      sudo ufw route allow in on "virbr$i" >/dev/null
    done
    info "UFW: τα VMs έχουν μόνο DNS/DHCP στον host και έξοδο στο internet"
  fi
  [[ -f /etc/default/ufw && "$DISABLE_IPV6" == "yes" ]] && { bkp /etc/default/ufw; sudo sed -i 's/^IPV6=.*/IPV6=no/' /etc/default/ufw; }
  sudo ufw --force enable >/dev/null && good "UFW ενεργό"
  sudo systemctl enable ufw >/dev/null 2>&1 || true

  # Unattended upgrades: Ubuntu security + (προαιρετικά) τα repos των εφαρμογών σου
  local -a tp=()
  if [[ "$ENABLE_UNATTENDED" == "yes" ]]; then
    local extra_lines=""
    if [[ "$AUTO_UPDATE_THIRD_PARTY" == "yes" ]]; then
      apt_get update >/dev/null 2>&1 || true
      mapfile -t tp < <(third_party_patterns)
      if (( ${#tp[@]} )); then
        extra_lines=$(printf '    "%s";\n' "${tp[@]}")
        info "Αυτόματα updates και από: ${tp[*]}"
      else
        warn "Δεν βρέθηκαν εξωτερικά repos για αυτόματα updates (οι εφαρμογές δεν προέρχονται από εξωτερικό repo;)"
      fi
      local tpj="${tp[*]:-}"
      if dpkg -s google-chrome-stable >/dev/null 2>&1 && ! grep -qi 'google' <<<"$tpj"; then
        skip "αυτόματα updates για το Chrome (δεν βρέθηκε origin στο repo του)"
      fi
      if dpkg -s firefox >/dev/null 2>&1 && ! grep -qi 'mozilla' <<<"$tpj"; then
        skip "αυτόματα updates για τον Firefox (δεν βρέθηκε origin στο repo του)"
      fi
      if [[ "$KEEPASSXC_SOURCE" == "ppa" ]] && dpkg -s keepassxc >/dev/null 2>&1 && ! grep -q 'LP-PPA-phoerious-keepassxc' <<<"$tpj"; then
        skip "αυτόματα updates για το KeePassXC (δεν βρέθηκε origin του PPA)"
      fi
    fi
    if [[ "$AUTO_UPDATE_MINT_REPO" != "yes" && "$AUTO_UPDATE_MINT_UPSTREAM" != "yes" ]] && grep -q "packages.linuxmint.com" < <(apt-cache policy thunderbird 2>/dev/null); then
      note "Το Thunderbird και τα πακέτα του Mint ΔΕΝ ενημερώνονται αυτόματα. Τρέχε μία φορά την εβδομάδα:  sudo apt update && sudo apt full-upgrade"
    fi
    write_file /etc/apt/apt.conf.d/52unattended-upgrades-local <<CONF
#clear Unattended-Upgrade::Allowed-Origins;
#clear Unattended-Upgrade::Origins-Pattern;
Unattended-Upgrade::Origins-Pattern {
    "origin=Ubuntu,archive=${UBU_CODENAME}-security";
${extra_lines}
};
Unattended-Upgrade::Automatic-Reboot "false";
Unattended-Upgrade::Remove-Unused-Dependencies "false";
Unattended-Upgrade::Remove-Unused-Kernel-Packages "true";
CONF
    write_file /etc/apt/apt.conf.d/20auto-upgrades <<'CONF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
CONF
    local uu; uu=$(sudo unattended-upgrade --dry-run -d 2>&1)
    if grep -qE 'Traceback|ValueError' <<<"$uu"; then
      skip "unattended-upgrades (σφάλμα στο dry-run)"
    else
      good "unattended-upgrades: το dry-run πέρασε"
      grep -m1 'Allowed origins' <<<"$uu" | sed 's/^/        /'
      local pat
      for pat in "${tp[@]}"; do
        grep -qF -- "$pat" <<<"$uu" || { warn "το pattern δεν εμφανίζεται στα Allowed origins: $pat"; skip "αυτόματα updates για: $pat"; }
      done
    fi
  fi

  # needrestart: μόνο λίστα, ποτέ αυτόματα restarts
  if dpkg -s needrestart >/dev/null 2>&1; then
    write_file /etc/needrestart/conf.d/50-local.conf <<'CONF'
$nrconf{restart} = 'l';
CONF
  fi

  # Δικαιώματα
  [[ -e /etc/crontab ]] && sudo chmod 600 /etc/crontab
  local d
  for d in /etc/cron.d /etc/cron.daily /etc/cron.hourly /etc/cron.weekly /etc/cron.monthly; do [[ -d "$d" ]] && sudo chmod 700 "$d"; done
  [[ -d /etc/sudoers.d ]] && sudo chmod 750 /etc/sudoers.d
  good "δικαιώματα cron/sudoers.d"

  [[ "$CONFIGURE_TIMESHIFT" == "yes" ]] && setup_timeshift
  [[ "$INSTALL_UPGRADE_BUTTON" == "yes" ]] && setup_upgrade_button
  [[ "$AUTO_MONTHLY_FULL_UPGRADE" == "yes" && "$INSTALL_UPGRADE_BUTTON" == "yes" ]] && setup_monthly_upgrade
}

# ============================== ΤΕΛΙΚΟΣ ΕΛΕΓΧΟΣ ==============================
run_audit() {  # run_audit <δευτερόλεπτα παρακολούθησης DNS (0 = παράλειψη)>
  local dns_secs="${1:-0}" X
  hdr "ΕΛΕΓΧΟΣ ΣΥΣΤΗΜΑΤΟΣ"
  PASS=0; FAIL=0
  sudo -v

  say; say "--- Ασφάλεια"
  X=$(sudo ufw status verbose 2>&1)
  grep -q 'Status: active' <<<"$X";  res "UFW ενεργό" $?
  grep -q 'deny (incoming)' <<<"$X"; res "UFW: deny στα εισερχόμενα" $?
  sudo aa-status --enabled >/dev/null 2>&1; res "AppArmor ενεργό" $?
  X=$(sudo passwd -S root 2>&1); awk '{print $2}' <<<"$X" | grep -q '^L$'; res "Ο root είναι κλειδωμένος" $?
  [[ $(awk -F: '$3==0' /etc/passwd | wc -l) -eq 1 ]]; res "Ένας μόνο λογαριασμός με UID 0" $?
  X=$(sudo awk -F: '($2==""){print $1}' /etc/shadow); [[ -z "$X" ]]; res "Κανένας λογαριασμός χωρίς κωδικό" $?
  local sb; sb=$(od -An -t u1 /sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c 2>/dev/null | awk '{print $NF}')
  [[ "$sb" == "1" ]]; res "Secure Boot ενεργό" $?

  local virbr ext
  virbr=$(ip -4 -o addr show 2>/dev/null | awk '$2 ~ /^virbr/{split($4,a,"/"); print a[1]}' | paste -sd'|')
  ext=$(ss -H -tuln | awk '{print $5}' | grep -vE '^(127\.|\[::1\]|[^ ]*%(lo|virbr[0-9]+):)' || true)
  if [[ -n "$virbr" && -n "$ext" ]]; then ext=$(grep -vE "^(${virbr//./\\.}):" <<<"$ext" || true); fi
  [[ -z "$ext" ]]; res "Καμία θύρα δεν ακούει προς τα έξω (εκτός loopback και virbr*)" $?
  [[ -n "$ext" ]] && sed 's/^/        ΑΚΟΥΕΙ: /' <<<"$ext"

  [[ $(sysctl -n kernel.kptr_restrict) -eq 2 ]];             res "sysctl kptr_restrict = 2" $?
  [[ $(sysctl -n kernel.dmesg_restrict) -eq 1 ]];            res "sysctl dmesg_restrict = 1" $?
  [[ $(sysctl -n kernel.unprivileged_bpf_disabled) -ge 1 ]]; res "sysctl unprivileged_bpf_disabled" $?
  [[ $(sysctl -n kernel.yama.ptrace_scope) -ge 1 ]];         res "sysctl yama.ptrace_scope" $?
  [[ $(sysctl -n net.ipv4.conf.all.log_martians) -eq 1 ]];   res "sysctl log_martians = 1" $?
  [[ $(sysctl -n net.ipv4.conf.all.accept_redirects) -eq 0 ]]; res "sysctl accept_redirects = 0" $?
  X=$(sudo unattended-upgrade --dry-run -d 2>&1); ! grep -qE 'Traceback|ValueError' <<<"$X"; res "unattended-upgrades διαβάζει τη ρύθμιση" $?
  say "  [INFO] $(grep -m1 'Allowed origins' <<<"$X")"
  say "  [INFO] Εκκρεμή updates: $(apt-get -s upgrade 2>/dev/null | grep -c '^Inst')"
  say "  [INFO] Κρυπτογραφημένα volumes (LUKS): $(lsblk -no TYPE 2>/dev/null | grep -c '^crypt$')"
  say "  [INFO] Αρχεία SUID:"; sudo find / -xdev -perm -4000 -type f 2>/dev/null | sort | sed 's/^/        /'

  if [[ "$VM_ISOLATION" == "yes" ]]; then
    sudo nft list table inet vmguard >/dev/null 2>&1; res "vmguard φορτωμένο" $?
    ! grep -qE 'Active: +yes' < <(sudo virsh net-info default 2>/dev/null); res "Το κοινό δίκτυο default είναι κλειστό" $?
    ! systemctl is-enabled --quiet nftables.service 2>/dev/null; res "nftables.service ανενεργό (δεν σβήνει το UFW)" $?
  fi

  if [[ "$CONFIGURE_TIMESHIFT" == "yes" ]]; then
    sudo python3 - "$(findmnt -no UUID /)" <<'PY' 2>/dev/null
import json,sys
c=json.load(open('/etc/timeshift/timeshift.json'))
ok=(c.get('backup_device_uuid')==sys.argv[1] and 'true' in (c.get('schedule_weekly'),c.get('schedule_monthly'))
    and '/var/lib/libvirt/images/**' in c.get('exclude',[]))
sys.exit(0 if ok else 1)
PY
    res "Timeshift: σωστός δίσκος, πρόγραμμα, εξαίρεση VMs" $?
    [[ -f /etc/cron.d/timeshift-hourly ]]; res "Timeshift: υπάρχει το cron job" $?
  fi
  if [[ "$AUTO_MONTHLY_FULL_UPGRADE" == "yes" && "$INSTALL_UPGRADE_BUTTON" == "yes" ]]; then
    systemctl is-enabled --quiet safe-full-upgrade.timer && systemctl is-active --quiet safe-full-upgrade.timer
    res "Μηνιαίο full upgrade ενεργό" $?
  fi

  say; say "--- Ανθεκτικότητα"
  for X in zip unzip 7z unrar xenity zenity notify-send; do command -v "$X" >/dev/null 2>&1; res "Υπάρχει το $X (scripts / αποσυμπίεση)" $?; done
  [[ $(systemctl --failed --no-legend | wc -l) -eq 0 ]]; res "Καμία αποτυχημένη υπηρεσία" $?
  X=$(sudo dpkg --audit 2>&1); [[ -z "$X" ]];             res "dpkg --audit καθαρό" $?
  sudo apt-get check >/dev/null 2>&1;                      res "apt-get check καθαρό" $?
  [[ -z "$(apt-mark showhold)" ]];                         res "Κανένα πακέτο σε hold" $?
  [[ -z "$(dpkg -l | awk '/^rc/')" ]];                     res "Κανένα πακέτο με ορφανές ρυθμίσεις (rc)" $?
  [[ $(df --output=pcent / | tail -1 | tr -dc '0-9') -lt 80 ]]; res "Ο δίσκος / είναι κάτω από 80%" $?
  X=$(sudo dmesg 2>/dev/null | grep -iE 'EXT4-fs error|I/O error|corrupt|Buffer I/O' || true); [[ -z "$X" ]]; res "Κανένα σφάλμα δίσκου στο dmesg" $?
  say "  [INFO] Error μηνύματα στο journal: $(journalctl -p 3 -b --no-pager 2>/dev/null | grep -vc '^-- ')"
  if command -v nvidia-smi >/dev/null 2>&1; then
    nvidia-smi -L >/dev/null 2>&1; res "NVIDIA driver φορτωμένος (nvidia-smi)" $?
  fi

  say; say "--- Ταχύτητα"
  say "  $(systemd-analyze 2>/dev/null | head -1)"
  say "  Ενεργές υπηρεσίες: $(systemctl list-units --type=service --state=running --no-legend | wc -l)"
  say "  Μνήμη (MB) used/total: $(free -m | awk '/^Mem:/{print $3"/"$2}')"

  say; say "--- Ιδιωτικότητα"
  local f
  for f in /etc/firefox/policies/policies.json /etc/opt/chrome/policies/managed/privacy.json /etc/thunderbird/policies/policies.json; do
    [[ -s "$f" ]]; res "Policy υπάρχει: $f" $?
  done
  X=$(NetworkManager --print-config 2>/dev/null | sed -n '/^\[connectivity\]/,/^$/p'); grep -q 'enabled=false' <<<"$X"; res "NetworkManager connectivity check κλειστό" $?
  if [[ "$DISABLE_IPV6" == "yes" ]]; then [[ $(cat /proc/sys/net/ipv6/conf/all/disable_ipv6) -eq 1 ]]; res "IPv6 κλειστό (εκτός loopback)" $?; fi
  X=$(dpkg -l 2>/dev/null | awk '/^ii/ && $2 ~ /^(popularity-contest|whoopsie|ubuntu-report|ubuntu-insights)$/{print $2}'); [[ -z "$X" ]]; res "Κανένα πακέτο τηλεμετρίας" $?
  ! command -v snap >/dev/null 2>&1;    res "Δεν υπάρχει snap" $?
  ! command -v flatpak >/dev/null 2>&1; res "Δεν υπάρχει flatpak" $?
  X=$(dpkg -l 2>/dev/null | awk '/^ii/ && $2 ~ /^(avahi-daemon|cups|cups-browsed|bluez|blueman)(:|$)/{print $2}'); [[ -z "$X" ]]; res "Δεν υπάρχουν avahi/cups/bluetooth" $?

  if (( dns_secs > 0 )); then
    say "  [INFO] Παρακολούθηση DNS για ${dns_secs} δευτερόλεπτα (μην αγγίξεις το σύστημα)..."
    local raw dns bad
    raw=$(mktemp)
    sudo timeout "$dns_secs" resolvectl monitor > "$raw" 2>&1
    dns=$(grep -oE '[A-Za-z0-9._-]+\.[A-Za-z]{2,} +IN +[A-Z0-9]+' "$raw" | awk '{print $1}' | sort | uniq -c | sort -rn)
    if [[ -z "$dns" ]]; then say "        (κανένα DNS query: το σύστημα είναι ήσυχο στο idle)"; else sed 's/^/        /' <<<"$dns"; fi
    bad=$(grep -iE 'ubuntu\.com|canonical|linuxmint\.com|metrics|telemetry|popcon' <<<"$dns" | grep -viE 'archive\.ubuntu|security\.ubuntu|packages\.linuxmint|ports\.ubuntu' || true)
    [[ -z "$bad" ]]; res "Καμία επικοινωνία με servers τηλεμετρίας/Canonical (εκτός repos)" $?
    rm -f "$raw"
  fi

  if command -v lynis >/dev/null 2>&1; then
    say; say "--- Lynis"
    sudo lynis audit system --quick --no-colors 2>&1 | grep -E 'Hardening index|Tests performed|Suggestions \(|warnings|Warnings \(' | sed 's/^/  /'
  fi
  say; say "  ΣΥΝΟΛΟ: PASS=$PASS  FAIL=$FAIL"
}

# ============================== ΤΕΛΙΚΗ ΑΝΑΦΟΡΑ ===============================
final_report() {
  hdr "ΤΕΛΙΚΗ ΑΝΑΦΟΡΑ"
  say "  Log:        $LOG"
  say "  Αντίγραφα:  $BKDIR"
  if (( ${#SKIPPED[@]} )); then
    say; say "  ΒΗΜΑΤΑ ΠΟΥ ΠΑΡΑΛΕΙΦΘΗΚΑΝ (χρειάζονται προσοχή, στείλε το log):"
    local s; for s in "${SKIPPED[@]}"; do say "    - $s"; done
  else
    say "  Κανένα βήμα δεν παραλείφθηκε."
  fi
  if (( ${#NOTES[@]} )); then
    say; say "  ΤΙ ΠΡΕΠΕΙ ΝΑ ΚΑΝΕΙΣ ΕΣΥ:"
    local n; for n in "${NOTES[@]}"; do say "    * $n"; done
  fi
  say; say "  Ό,τι ζει στο home σου (π.χ. ~/.config/Thunar/uca.xml, το zip_selected.sh, ~/.config/systemd/user, ~/.config/rclone) πρέπει να επαναφερθεί από το backup."
  say "  Μετά την επαναφορά των user timers:  systemctl --user daemon-reload && systemctl --user enable --now <timer>"
  say; say "  Αυτόματα updates: Ubuntu security και, αν AUTO_UPDATE_THIRD_PARTY=yes, τα repos των Firefox/Chrome/Thunderbird/KeePassXC."
  say "  Με τις προεπιλογές: full upgrade αυτόματα κάθε μήνα (και από το μενού), snapshots εβδομαδιαία/μηνιαία. Reboot κάνεις εσύ."
  say "  Όσα δεν καλύπτονται (Ubuntu -updates, πακέτα Mint) θέλουν το System Full Upgrade ή χειροκίνητα. Οι security kernels μπαίνουν αυτόματα:"
  say "      sudo apt update && sudo apt full-upgrade"
  say "  Έλεγχος οποιαδήποτε στιγμή:  bash $(basename "$0") --audit"
}

# ============================== MAIN ========================================
main() {
  local a
  for a in "$@"; do
    case "$a" in
      --audit)     MODE="audit" ;;
      --no-reboot) AUTO_REBOOT="no" ;;
      --force)     FORCE_OS="yes" ;;
      -h|--help)   usage; exit 0 ;;
      *)           die "Άγνωστη επιλογή: $a (δες --help)" ;;
    esac
  done

  [[ $EUID -ne 0 ]] || die "Μην τρέχεις το script ως root. Τρέξε το ως κανονικός χρήστης."
  mkdir -p "$BKDIR"
  exec > >(tee -a "$LOG") 2>&1
  trap cleanup EXIT

  say "mint_perfection.sh | $(date '+%F %T') | $(hostname) | kernel $(uname -r) | mode=$MODE"
  preflight

  if [[ "$MODE" == "audit" ]]; then run_audit 90; exit 0; fi

  say
  say "Ξεκινά σε ${START_DELAY} δευτερόλεπτα. Ctrl+C για ακύρωση."
  sleep "$START_DELAY"

  phase_debloat
  phase_repos
  phase_upgrade
  phase_apps
  phase_nvidia
  phase_privacy
  phase_hardening
  run_audit 0
  final_report

  if [[ "$AUTO_REBOOT" == "yes" ]]; then
    say; say "Reboot σε ${REBOOT_DELAY} δευτερόλεπτα (Ctrl+C για ακύρωση)..."
    sleep "$REBOOT_DELAY"
    sudo systemctl reboot
  else
    say; say "Κάνε reboot για να ισχύσουν όλα (kernel, NVIDIA, groups libvirt/kvm)."
  fi
}

main "$@"
