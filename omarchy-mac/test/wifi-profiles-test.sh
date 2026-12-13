#!/bin/bash

# NetworkManager on iwd asks a secret agent, which Omarchy does not run, for a
# new key for every network it saved before, so setup gives iwd the profile
# NetworkManager writes for a new connection.
set -euo pipefail
source "$(dirname "$0")/base-test.sh"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
"$ROOT/install" "$work/root"
marker=/var/lib/omarchy-mac/wifi-iwd-migrated
helper="$work/root/usr/lib/omarchy-mac/wifi-iwd-profiles"
sed -i "s|$marker|$work/root$marker|g" "$helper"
state="$work/iwd"
mkdir -p "$work/bin" "$work/nm"
cat >"$work/bin/omarchy-hw-platform" <<'STUB'
#!/bin/bash
echo aarch64-apple
STUB
stub_apple_predicate "$work/bin"
cat >"$work/bin/NetworkManager" <<'STUB'
#!/bin/bash
[[ $* == "--print-config" ]] && printf '[device]\nwifi.backend=%s\n' "${BACKEND:-iwd}"
STUB
# nmcli lists $NM/connections as TIMESTAMP:UUID:TYPE and prints a connection's
# fields from $NM/<uuid>, one per line in the order the helper asks for them.
# Like nmcli, it prints a key as the eight characters <hidden> unless asked to
# show secrets, and escapes : and \ unless told not to.
cat >"$work/bin/nmcli" <<'STUB'
#!/bin/bash
set -eu
if [[ $1 == "connection" && $2 == "modify" ]]; then
  [[ $# == 6 && $3 == "uuid" && $5 == "connection.interface-name" && -z $6 ]] || exit 1
  [[ ${FAIL_MODIFY:-} != "$4" ]] || exit 1
  echo "$4" >>"$NM/modified"
  sed -i '/^interface-name=/d' "$NM/$4.nmconnection"
  exit
fi
if [[ ${*: -2:1} != uuid ]]; then
  [[ ${OFFLINE:-no} != "yes" ]] || exit 1
  cat "$NM/connections"
  exit
fi
script=
[[ $* == *--show-secrets* ]] || script='9s/.*/<hidden>/;'
[[ $* == *'--escape no'* ]] || script+='s/[\\:]/\\&/g'
uuid=${*: -1}
[[ ${FAIL_READ:-} != "$uuid" ]] || exit 1
sed "$script" "$NM/$uuid"
if [[ $* == *",connection.interface-name "* && -f $NM/$uuid.nmconnection ]]; then
  sed -n 's/^interface-name=//p' "$NM/$uuid.nmconnection"
fi
STUB
chmod +x "$work/bin/"*
export PATH="$work/bin:$PATH" NM="$work/nm" OMARCHY_MAC_IWD_STATE="$state"

# A saved connection: UUID, last use, then id, SSID, mode, hidden, autoconnect,
# permissions and, unless the network is open, key management, flags and key.
connection() {
  echo "$2:$1:802-11-wireless" >>"$NM/connections"
  printf '%s\n' "${@:3}" >"$NM/$1"
}
hex=$(printf '0123456789abcdef%.0s' 1 2 3 4)
connection home 300 Home 'Home Net' infrastructure no yes '' wpa-psk 0 'correct horse'
connection cafe 290 Cafe "Joe's Café" infrastructure no yes '' sae 0 sesame
connection office 280 Office Office '' no yes '' wpa-psk 0 "$hex"
connection attic 270 Attic Attic infrastructure yes no '' wpa-psk 0 'up the ladder'
connection escapes 260 Escapes Escapes infrastructure no yes '' wpa-psk 0 ' back\slash:1'
# The older connection for a network is listed first.
connection shared-old 900 'Shared old' Shared infrastructure no yes '' wpa-psk 0 old-password
connection shared-new 1000 Shared Shared infrastructure no yes '' wpa-psk 0 new-password
# None of these is NetworkManager's to hand to iwd: agent-owned, unsaved and
# missing keys, a connection limited to one user, enterprise and open networks,
# and an access point the Mac runs itself.
connection agent 250 Agent Agent infrastructure no yes '' wpa-psk 1 agent-password
connection unsaved 240 Unsaved Unsaved infrastructure no yes '' wpa-psk 2 unsaved-password
connection nokey 235 Nokey Nokey infrastructure no yes '' sae 0 ''
connection alice 230 Alice Alice infrastructure no yes user:alice wpa-psk 0 alice-password
connection campus 220 Campus Campus infrastructure no yes '' wpa-eap 0 campus-password
connection open 210 Open Open infrastructure no yes ''
connection hotspot 200 Hotspot Hotspot ap no yes '' wpa-psk 0 hotspot-password
profile() { grep -v '^#' "$state/$1.psk"; }

# NetworkManager owns the keyfiles and changes only the named UUID.
keyfile() {
  printf '[connection]\ntype=%s\ninterface-name=%s\n' "$2" "$3" >"$NM/$1.nmconnection"
  chmod 600 "$NM/$1.nmconnection"
}
keyfile home wifi wld0
printf '[wifi]\nssid=Home Net\n[wifi-security]\nkey-mgmt=wpa-psk\npsk=correct horse\n' >>"$NM/home.nmconnection"
sed '/^interface-name=/d' "$NM/home.nmconnection" >"$work/expected"
keyfile office wifi wlp1s0
keyfile cafe wifi wlan0
keyfile attic wifi custom0
keyfile alice wifi wld0
keyfile agent wifi wld0
keyfile hotspot wifi wld0
for name in ethernet thunderbolt; do
  echo "400:$name:802-3-ethernet" >>"$NM/connections"
  keyfile "$name" ethernet wld0
done

out=$(OFFLINE=yes "$helper") || fail 'an offline install defers migration'
[[ ! -e $work/root$marker && ! -e $NM/modified ]] || fail 'no daemon means no migration marker'

out=$(BACKEND=wpa_supplicant "$helper") || fail 'another backend is not an error' "$out"
[[ -z $out && ! -e $state && ! -e $NM/modified && ! -e $work/root$marker ]] || fail 'NetworkManager on wpa_supplicant gives iwd nothing' "$out"
pass 'nothing is written unless NetworkManager is configured for iwd'

out=$("$helper") || fail 'the saved networks are carried over' "$out"
[[ -f $NM/modified && $(<"$NM/modified") == $'home\noffice' ]] || fail 'only saved Wi-Fi profiles with old wl names lose their pin'
cmp -s "$work/expected" "$NM/home.nmconnection" && [[ $(stat -c %a "$NM/home.nmconnection") == 600 ]] ||
  fail 'the wld0 profile keeps its SSID, PSK and private mode'
[[ -f $work/root$marker ]] || fail 'a completed migration needs no boot fallback'
pass 'wld0 and wlp1s0 profiles can match wlan0 without changing private keys or unrelated connections'
[[ $(profile 'Home Net') == $'[Security]\nPassphrase=correct horse' ]] || fail 'a passphrase is carried over' "$(profile 'Home Net')"
[[ $(stat -c %a "$state") == 700 && $(stat -c %a "$state/Home Net.psk") == 600 ]] || fail 'the profiles are private to root'
[[ $(profile '=4a6f65277320436166c3a9') == $'[Security]\nPassphrase=sesame' ]] ||
  fail 'an SSID beyond letters, digits, space, - and _ is named by its bytes, and SAE takes any passphrase'
[[ $(profile Office) == $'[Security]\nPreSharedKey='"$hex" ]] || fail 'a 64-digit hex key is a pre-shared key'
[[ $(profile Attic) == $'[Settings]\nAutoConnect=false\nHidden=true\n\n[Security]\nPassphrase=up the ladder' ]] ||
  fail 'a hidden network kept from autoconnecting stays so' "$(profile Attic)"
[[ $(profile Escapes) == '[Security]'$'\n''Passphrase=\sback\\slash:1' ]] ||
  fail 'a backslash and a leading space are escaped' "$(profile Escapes)"
grep -Fxq 'Gave iwd the saved Wi-Fi network Home Net' <<<"$out" || fail 'each carried-over network is reported' "$out"
pass 'saved WPA-PSK and SAE networks get the profile NetworkManager writes for a new connection'

[[ $(LC_ALL=C ls -A "$state") == $'=4a6f65277320436166c3a9.psk\nAttic.psk\nEscapes.psk\nHome Net.psk\nOffice.psk\nShared.psk' ]] ||
  fail 'no other connection gets a profile' "$(ls -A "$state")"
[[ $(profile Shared) == $'[Security]\nPassphrase=new-password' ]] || fail 'the most recently used connection for a network wins'
pass 'agent-owned, unsaved, missing and single-user keys, enterprise, open and access point connections get none, and the newest connection wins'

printf '[Security]\nPassphrase=changed in iwd\n' >"$state/Home Net.psk"
rm "$NM/modified"
keyfile office wifi wld1
out=$("$helper") || fail 'setup runs again' "$out"
[[ ! -e $NM/modified ]] || fail 'setup neither rewrites unpinned profiles nor removes later pins' "$out"
[[ $(<"$state/Home Net.psk") == $'[Security]\nPassphrase=changed in iwd' && -z $out ]] || fail 'a profile iwd already has stays' "$out"
pass 'a profile iwd already has stays when setup runs again'

sed -n '/^if \[\[ -z \$root \]\]; then$/,/^fi$/p' "$ROOT/bin/omarchy-mac-setup-system" |
  grep -Fxq '  "$root/usr/lib/omarchy-mac/wifi-iwd-profiles"' || fail 'system setup runs the helper on the live machine only'
pass 'system setup gives iwd the saved networks on the live machine only'

# A package-only install may never run live setup. Exercise the installed fallback.
unit=omarchy-mac-wifi-iwd-profiles.service
units=$work/root/usr/lib/systemd/system
[[ $(readlink "$units/NetworkManager.service.wants/$unit") == "../$unit" ]] || fail 'NetworkManager pulls in the migration'
for setting in 'After=NetworkManager.service' "ConditionPathExists=!$marker" 'ExecStart=/usr/lib/omarchy-mac/wifi-iwd-profiles'; do
  grep -Fxq "$setting" "$units/$unit" || fail "the migration unit needs $setting"
done
stub_systemd_boot_targets "$work/root"
install -m755 "$work/bin/omarchy-hw-apple-silicon" "$work/root/usr/bin/"
systemd-analyze --root="$work/root" verify --man=no "/usr/lib/systemd/system/$unit" || fail 'systemd accepts the migration unit'
rm "$work/root$marker"
keyfile home wifi wld0
FAIL_READ=home "$helper"
[[ ! -e $work/root$marker && $(<"$NM/modified") == "office" ]] || fail 'a read failure stays retryable without blocking other profiles'
FAIL_MODIFY=home "$helper"
[[ ! -e $work/root$marker && $(<"$NM/modified") == "office" ]] || fail 'an update failure stays retryable'
out=$("$helper") || fail 'the boot fallback runs with existing iwd profiles'
[[ -f $work/root$marker && $(<"$NM/modified") == $'office\nhome' && $(profile 'Home Net') == $'[Security]\nPassphrase=changed in iwd' ]] ||
  fail 'an existing iwd profile does not hide a stale NetworkManager pin'
pass 'package-only installs repair stale pins once NetworkManager starts and retry incomplete migrations'
