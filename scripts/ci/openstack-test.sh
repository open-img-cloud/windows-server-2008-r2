#!/usr/bin/env bash
# Boots an image from the private vault on a real OpenStack (Infomaniak
# Public Cloud) and checks what the local smoke test can only simulate:
#   1. the instance reaches ACTIVE from a Glance image with the README
#      properties,
#   2. Cloudbase-Init takes the instance name from the Nova metadata server
#      (serial console),
#   3. the generated Administrator password is readable with
#      `nova get-password` (decrypted with the instance key),
#   4. that password opens an RDP session (NLA), and a wrong one does not.
# Every resource carries a per-run tag and is deleted on exit. The password
# is masked in the logs (the repository is public).
#
# Usage: scripts/ci/openstack-test.sh IMAGE.qcow2
# Needs: openstack (python-openstackclient), jq, openssl, xvfb-run, xfreerdp,
# and the OS_* variables of an application credential.
set -euo pipefail

image="${1:?usage: scripts/ci/openstack-test.sh IMAGE.qcow2}"
# Short: the server name becomes the Windows hostname, which Cloudbase-Init
# cuts to 15 characters (NetBIOS).
tag="oic-$(openssl rand -hex 4)"
boot_timeout_min="${BOOT_TIMEOUT_MIN:-45}"
work=$(mktemp -d)
fip=""

cleanup() {
  status=$?
  if [[ $status -ne 0 ]]; then
    echo "--- last lines of the serial console ---"
    openstack console log show --lines 60 "$tag" 2>/dev/null | tr -d '\r' || true
  fi
  echo "cleanup $tag"
  openstack server delete --wait "$tag" >/dev/null 2>&1 || true
  [[ -n "$fip" ]] && { openstack floating ip delete "$fip" >/dev/null 2>&1 || true; }
  openstack security group delete "$tag" >/dev/null 2>&1 || true
  openstack keypair delete "$tag" >/dev/null 2>&1 || true
  openstack image delete "$tag" >/dev/null 2>&1 || true
  rm -rf "$work"
  exit "$status"
}
trap cleanup EXIT

openstack token issue -f value -c id >/dev/null
echo "ok: authenticated (region $OS_REGION_NAME)"

# The properties the README tells users to set.
openstack image create --private --disk-format qcow2 --container-format bare \
  --file "$image" --tag "$tag" \
  --property os_type=windows --property os_distro=windows \
  --property hw_qemu_guest_agent=yes \
  "$tag" >/dev/null
echo "ok: Glance image active ($(du -h "$image" | cut -f1))"

ssh-keygen -q -t rsa -b 2048 -m PEM -N '' -C "$tag" -f "$work/key"
openstack keypair create --public-key "$work/key.pub" "$tag" >/dev/null
openstack security group create --description "$tag" "$tag" >/dev/null
openstack security group rule create --proto tcp --dst-port 3389 "$tag" >/dev/null
openstack security group rule create --proto icmp "$tag" >/dev/null

net=""
while read -r id name; do
  if [[ -n "$(openstack subnet list --network "$id" --ip-version 4 -f value -c ID)" ]]; then
    net="$name"; break
  fi
done < <(openstack network list --internal -f value -c ID -c Name)
[[ -n "$net" ]] || { echo "FAIL: no internal network with an IPv4 subnet"; exit 1; }

# Smallest public flavor with 4 GB of RAM and a disk larger than the 40 GB
# image, so that C: has something to grow into. By id: Nova rejects the
# name filter the client uses to resolve a flavor name.
read -r flavor_id flavor_name flavor_disk < <(openstack flavor list --public --long -f json | jq -r '
  [.[] | select(.RAM >= 4096 and .Disk > 40)] | sort_by(.Disk, .RAM, .VCPUs) | first
  | "\(.ID) \(.Name) \(.Disk)"')
[[ -n "$flavor_id" && "$flavor_id" != null ]] || { echo "FAIL: no flavor with 4 GB and more than 40 GB of disk"; exit 1; }

openstack server create --image "$tag" --flavor "$flavor_id" --key-name "$tag" \
  --security-group "$tag" --network "$net" --wait "$tag" >/dev/null
echo "ok: instance ACTIVE (flavor $flavor_name, network $net)"

ip=$(openstack server show "$tag" -f json -c addresses | python3 -c '
import ipaddress, re, sys
ips = re.findall(r"\b(?:\d{1,3}\.){3}\d{1,3}\b", sys.stdin.read())
print(next((i for i in ips if ipaddress.ip_address(i).is_global), ""))')
if [[ -z "$ip" ]]; then
  extnet=$(openstack network list --external -f value -c Name | head -n1)
  fip=$(openstack floating ip create --description "$tag" "$extnet" -f value -c floating_ip_address)
  openstack server add floating ip "$tag" "$fip"
  ip="$fip"
fi

deadline=$(( $(date +%s) + boot_timeout_min * 60 ))
started=$(date +%s)

# Cloudbase-Init logs to COM1, which Nova keeps as the console log. The
# hostname line is written just before the reboot it asks for, and Nova
# has been seen to miss it: the password from the metadata server is the
# gate, the hostname line a check made on the way (the boot test checks the
# hostname itself).
hostname_seen=""
enc=""
until [[ -n "$enc" ]]; do
  if [[ -z "$hostname_seen" ]] && openstack console log show "$tag" 2>/dev/null | grep -q "Setting hostname: $tag"; then
    hostname_seen=1
    echo "ok: hostname $tag from the Nova metadata server after $(( $(date +%s) - started )) s"
  fi
  enc=$(python3 - "$tag" <<'PY'
import sys, openstack
conn = openstack.connect()
print(conn.compute.get_server_password(conn.compute.find_server(sys.argv[1])) or "")
PY
)
  [[ -n "$enc" ]] && break
  (( $(date +%s) < deadline )) || { echo "FAIL: no password stored for nova get-password"; exit 1; }
  sleep 20
done
[[ -n "$hostname_seen" ]] || echo "note: no 'Setting hostname: $tag' line in the Nova console log"
password=$(printf '%s' "$enc" | base64 -d \
  | openssl pkeyutl -decrypt -inkey "$work/key" -pkeyopt rsa_padding_mode:pkcs1)
echo "::add-mask::$password"
echo "ok: nova get-password returns a password of ${#password} characters after $(( $(date +%s) - started )) s"

until timeout 5 bash -c "</dev/tcp/$ip/3389" 2>/dev/null; do
  (( $(date +%s) < deadline )) || { echo "FAIL: RDP port never opened"; exit 1; }
  sleep 10
done

# +auth-only: NLA (CredSSP) authentication only, no session window.
rdp() {
  xvfb-run -a xfreerdp /v:"$ip" /u:Administrator /p:"$1" /cert:ignore +auth-only /sec:nla \
    >"$work/rdp.log" 2>&1
}
if rdp "${password}x"; then
  echo "FAIL: RDP accepted a wrong password"; exit 1
fi
ok=""
for _ in 1 2 3 4 5 6; do
  if rdp "$password"; then ok=1; break; fi
  (( $(date +%s) < deadline )) || break
  sleep 20
done
if [[ -z "$ok" ]]; then
  echo "FAIL: the nova get-password password does not open an RDP session"
  grep -v -- "$password" "$work/rdp.log" | tail -n 20
  # Once more with the TLS details (protocol, OpenSSL error), without
  # the password in the output.
  xvfb-run -a xfreerdp /v:"$ip" /u:Administrator /p:"${password}x" /cert:ignore +auth-only /sec:nla \
    /log-level:DEBUG 2>&1 | grep -i -E 'tls|ssl|openssl|cipher|protocol' | grep -v -- "$password" | tail -n 30 || true
  # The TLS handshake of the RDP listener on its own: X.224 negotiation
  # (TLS and CredSSP requested), then TLS with several client settings.
  python3 - "$ip" <<'PY' || true
import socket, ssl, struct, sys
ip = sys.argv[1]
neg = struct.pack("<BBHI", 1, 0, 8, 3)
x224 = bytes([6 + len(neg), 0xE0, 0, 0, 0, 0, 0]) + neg
tpkt = struct.pack(">BBH", 3, 0, 4 + len(x224)) + x224
# Which part fails: the cipher choice, or the SHA-1 signature of the
# ECDHE key exchange (refused by OpenSSL 3 from security level 1).
probes = (
    ("python default", None),
    ("OpenSSL DEFAULT (like FreeRDP)", "DEFAULT"),
    ("ECDHE-RSA-AES128-SHA, level 1", "ECDHE-RSA-AES128-SHA:@SECLEVEL=1"),
    ("ECDHE-RSA-AES128-SHA, level 0", "ECDHE-RSA-AES128-SHA:@SECLEVEL=0"),
    ("AES128-SHA256 only, level 2", "AES128-SHA256:@SECLEVEL=2"),
    ("everything, level 0", "ALL:@SECLEVEL=0"),
)
for label, ciphers in probes:
    s = socket.create_connection((ip, 3389), timeout=15)
    s.sendall(tpkt)
    cc = s.recv(64)
    sel = struct.unpack("<I", cc[15:19])[0] if len(cc) >= 19 and cc[11] == 2 else None
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE
    ctx.maximum_version = ssl.TLSVersion.TLSv1_2
    if ciphers:
        ctx.minimum_version = ssl.TLSVersion.TLSv1
        ctx.set_ciphers(ciphers)
    try:
        t = ctx.wrap_socket(s)
        print(f"tls probe {label}: selected protocol {sel}, {t.version()} {t.cipher()[0]}")
        t.close()
    except Exception as e:
        print(f"tls probe {label}: selected protocol {sel}, {type(e).__name__}: {e}")
        s.close()
PY
  exit 1
fi
echo "ok: the nova get-password password opens an RDP session, a wrong one is refused"
echo "openstack test passed"
