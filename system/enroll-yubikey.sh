# shellcheck shell=bash
# enroll-yubikey: enrolls the plugged-in YubiKey's FIDO2 interface in this
# host's LUKS volumes, so a touch unlocks them at boot (system/yubikey.nix).
# system/yubikey.nix prepends the host's facts: $ENROLL_HOST and the parallel
# arrays $ENROLL_VOLUME_NAMES and $ENROLL_VOLUME_DEVICES, from the disko layout.

usage() {
  cat <<EOF
usage: enroll-yubikey [--another] [--volume NAME]... [--backup-dir DIR | --no-backup]

Enrolls the plugged-in YubiKey in $ENROLL_HOST's LUKS volumes
(${ENROLL_VOLUME_NAMES[*]}). Asks for the disk passphrase once, then the
YubiKey flashes for touches (two per volume). The passphrase keeps working
as the fallback.

  --another         enroll this YubiKey even where one is enrolled already,
                    e.g. a spare. Plug in only the new key. If the volumes
                    hold different numbers of keys (say an earlier run
                    stopped partway), name the ones to add it to with
                    --volume, so no volume gets the same key twice.
  --volume NAME     only this volume; give it again for more.
  --backup-dir DIR  where to save the LUKS headers before changing them.
                    Default: /root/luks-header-backups, or no backup when run
                    from a live installer, whose disk was just formatted.
  --no-backup       don't save the headers.

On a new machine, run it from the installer after disko, before
nixos-install:  nix run .#enroll-yubikey-$ENROLL_HOST
EOF
}

die() {
  echo "enroll-yubikey: $*" >&2
  exit 1
}

args=("$@")
another=0 backup=auto backup_dir=
picked=()
while (($#)); do
  case $1 in
    --another) another=1 ;;
    --volume)
      (($# >= 2)) || die "--volume needs a name"
      found=
      for i in "${!ENROLL_VOLUME_NAMES[@]}"; do
        if [[ ${ENROLL_VOLUME_NAMES[i]} == "$2" ]]; then found=$i; fi
      done
      [[ -n $found ]] || die "no volume $2 here (${ENROLL_VOLUME_NAMES[*]})"
      picked+=("$found")
      shift
      ;;
    --no-backup) backup=no ;;
    --backup-dir)
      (($# >= 2)) || die "--backup-dir needs a directory"
      backup=yes backup_dir=$2
      shift
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      usage >&2
      exit 2
      ;;
  esac
  shift
done
if ((${#picked[@]} == 0)); then
  picked=("${!ENROLL_VOLUME_NAMES[@]}")
fi

# The LUKS headers are root's to read and change: re-run under sudo with
# the same arguments.
if ((EUID != 0)); then
  exec sudo -- "$0" "${args[@]}"
fi

fido2_tokens() {
  cryptsetup luksDump --dump-json-metadata "$1" |
    jq '[.tokens[] | select(.type == "systemd-fido2")] | length'
}
counts=()
summary=
for i in "${picked[@]}"; do
  name=${ENROLL_VOLUME_NAMES[i]} dev=${ENROLL_VOLUME_DEVICES[i]}
  [[ -b $dev ]] || die "$name: $dev isn't there; is this $ENROLL_HOST?"
  cryptsetup isLuks --type luks2 "$dev" ||
    die "$name: $dev isn't LUKS2, which systemd-cryptenroll needs"
  counts[i]=$(fido2_tokens "$dev")
  summary+=" $name ${counts[i]},"
done

# Without --another: the picked volumes with no YubiKey yet. With it: all
# the picked volumes. Which key is in a header can't be told without
# touching it, so when the counts differ, a guess could enroll the same key
# twice: ask for --volume instead.
todo=()
if ((another)); then
  for i in "${picked[@]}"; do
    if ((counts[i] != counts[picked[0]])); then
      die "the volumes hold different numbers of YubiKeys (${summary%,});" \
        "say which get this one with --volume NAME"
    fi
  done
  todo=("${picked[@]}")
else
  for i in "${picked[@]}"; do
    if ((counts[i] == 0)); then
      todo+=("$i")
    else
      echo "${ENROLL_VOLUME_NAMES[i]}: a YubiKey is enrolled already; skipping (--another adds one more)"
    fi
  done
fi
((${#todo[@]})) || exit 0

# systemd-cryptenroll --fido2-device=auto needs exactly one FIDO2 device.
fido2_devices=$(systemd-cryptenroll --fido2-device=list 2>&1 | grep -c '^/dev/hidraw' || true)
((fido2_devices == 1)) ||
  die "plug in exactly one YubiKey (found $fido2_devices FIDO2 devices)"

# The passphrase, asked once and kept only in a root-only file in /run
# (tmpfs), which goes on exit. It is tried on every volume; one it doesn't
# open asks for its own. IFS= keeps leading and trailing whitespace.
umask 077
keydir=$(mktemp -d -p /run enroll-yubikey.XXXXXX)
trap 'rm -rf -- "$keydir"' EXIT
ask() {
  local pass
  IFS= read -rsp "$1" pass </dev/tty
  echo >/dev/tty
  printf '%s' "$pass" >"$keydir/key"
}
ask "Passphrase for $ENROLL_HOST's disk: "
for i in "${todo[@]}"; do
  name=${ENROLL_VOLUME_NAMES[i]} dev=${ENROLL_VOLUME_DEVICES[i]}
  tries=0
  until cryptsetup open --test-passphrase --key-file "$keydir/key" "$dev" 2>/dev/null; do
    ((++tries < 3)) || die "$name: passphrase rejected three times"
    ask "That doesn't open $name. Passphrase for $name: "
  done
  cp "$keydir/key" "$keydir/$i"
done

# Back up each header before changing it, root-only like the header itself
# (cryptsetup writes the file 0400, the umask makes the directories 0700).
# A live installer's root is a tmpfs: its disk was just formatted, with
# nothing on it to lose, and a copy there would vanish at reboot anyway.
if [[ $backup == auto ]]; then
  if [[ $(findmnt -no FSTYPE /) == tmpfs ]]; then
    backup=no
    echo "Running from a live system: no header backup (--backup-dir DIR makes one)."
  else
    backup=yes
  fi
fi
if [[ $backup == yes ]]; then
  dir=${backup_dir:-/root/luks-header-backups}/$ENROLL_HOST-$(date +%Y%m%d-%H%M%S)
  mkdir -p -- "$dir"
  for i in "${todo[@]}"; do
    cryptsetup luksHeaderBackup "${ENROLL_VOLUME_DEVICES[i]}" \
      --header-backup-file "$dir/${ENROLL_VOLUME_NAMES[i]}.img"
  done
  cat <<EOF
LUKS headers saved in $dir, readable by root only.
A copy on this disk can't rescue this disk: copy it to other media, e.g.
  sudo cp -r $dir /run/media/\$USER/<usb>/
and keep it out of git. Together with today's passphrase, this backup
unlocks the volumes even after you change the passphrase, so guard it like
the passphrase.
EOF
fi

for i in "${todo[@]}"; do
  name=${ENROLL_VOLUME_NAMES[i]} dev=${ENROLL_VOLUME_DEVICES[i]}
  before=$(fido2_tokens "$dev")
  echo "$name: touch the YubiKey each time it flashes (twice)."
  systemd-cryptenroll --unlock-key-file="$keydir/$i" \
    --fido2-device=auto --fido2-with-client-pin=no "$dev"
  after=$(fido2_tokens "$dev")
  ((after > before)) || die "$name: no new FIDO2 token in the header"
done

cat <<EOF
Done. The passphrase still works as the fallback. Reboot to check: with the
YubiKey in, it flashes once per volume and a touch unlocks each. Without it,
the passphrase prompt comes after about five seconds.
EOF
