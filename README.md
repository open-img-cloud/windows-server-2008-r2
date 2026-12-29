# Windows Server 2008 R2 SP1: build your own cloud image

<p>
  <a href="https://github.com/open-img-cloud/windows-server-2008-r2/actions/workflows/lint.yml"><img alt="Lint" src="https://github.com/open-img-cloud/windows-server-2008-r2/actions/workflows/lint.yml/badge.svg"></a>
  <a href="LICENSE"><img alt="License" src="https://img.shields.io/badge/license-GPL--2.0-blue"></a>
</p>

> **Build your own: no published image.** This repository holds the tooling
> to build a Windows Server 2008 R2 SP1 x64 cloud image for **OpenStack** or
> **Proxmox VE** from **your own** Windows Server 2008 R2 DVD, on a Linux host
> with KVM. openimages.cloud does not distribute Windows images.

> **Security warning.** Windows Server 2008 R2 reached the end of its extended
> support in January 2020. The image built here carries every public update
> up to that date, nothing after it (later fixes were paid Extended Security
> Updates). Use it only for legacy workloads, isolated from the Internet.

## What you get

One compressed, sysprepped `qcow2` per build:

- Windows Server 2008 R2 **SP1** x64, Standard, Enterprise or Datacenter
  (full installation or Server Core);
- patched to **January 2020**: servicing stack (KB4490628), SHA-2 code
  signing support (KB4474419), the January 2020 servicing stack
  (KB4536952), then the January 2020 monthly rollup (KB4534310);
- Remote Desktop over TLS 1.1 and 1.2 (Schannel server side enabled; the
  RDP support of KB3080079 is in the rollup): current clients refuse a
  TLS 1.0 handshake. At first boot each instance makes its own Remote
  Desktop key and a certificate signed with SHA-256 (the one Windows makes
  is signed with SHA-1, and OpenSSL 3 clients such as FreeRDP could not
  connect);
- Cloudbase-Init runs with `OPENSSL_ia32cap=~0x0`: its OpenSSL 1.0.2d
  crashes in the SHA-1 code for the CPU SHA extensions, before posting the
  password;
- PowerShell 2.0 and WinRM 2.0 (built in);
- VirtIO drivers for 2008 R2 (storage virtio-blk and virtio-scsi, network,
  balloon, serial, RNG, pvpanic) and the QEMU guest agent (without VSS);
- Cloudbase-Init 0.9.11: hostname, Administrator password, SSH keys and
  user data from the config drive or the metadata service, C: extended to
  the disk size;
- Remote Desktop and ping allowed, no hibernation, high performance power
  plan;
- **BIOS** for now: Windows Server 2008 R2 can boot under UEFI, not built yet.

## Licensing and activation

Licensing is the operator's job; the kit does not change it.

- The CI builds from the Windows Server 2008 R2 SP1 **evaluation** DVD
  (build 7601), which installs without a product key: Windows runs as an
  evaluation, for testing only. The evaluation terms do not grant a right
  to redistribute it ([Microsoft license terms][ms-useterms]). Do not
  publish images built from it.
- A retail or volume licensing DVD asks for a key: add a `ProductKey`
  element to `UserData` in `packer/autounattend.xml.pkrtpl` (a public KMS
  client setup key, [GVLK][gvlk], installs it unactivated).
- With your own licence: enter your product key after the first boot
  (`slmgr -ipk <key>`, then `slmgr -ato`), or point the instance to your KMS
  server.

## How the build works

As for the Windows Server 2008 kit, Packer does not connect to the VM
(`communicator = "none"`). Everything runs
inside the guest, from a second CD (`OIC_SETUP`) assembled by
`scripts/build.sh`:

1. Windows Setup with `autounattend.xml` (VirtIO storage driver loaded in
   WinPE, every VirtIO driver staged into the system).
2. First logon: `setup\oic\start.cmd` registers `setup\oic\setup.cmd` as a
   startup task running as SYSTEM.
3. `setup.cmd` installs one package per boot: KB4490628, KB4474419,
   KB4536952, KB4534310, then the QEMU guest agent and
   Cloudbase-Init, applies the image settings, cleans up and runs
   `sysprep /generalize /oobe /shutdown`.
4. Packer waits for the VM to power off and compresses the disk.

Progress goes to the first serial port (`-var serial_log=...`), one line per
step; the last line is `OIC-SETUP-DONE`, or `OIC-SETUP-FAILED` followed by a
power off. No network access is needed during the build.

## Prerequisites

Linux x86_64 with KVM (`/dev/kvm` writable), `qemu-system-x86_64`,
`qemu-img`, `xorriso`, `sha256sum`, [Packer][packer] 1.10 or later. About
3 to 4 hours on 2 vCPUs, 4 GiB of RAM, 50 GB of disk.

## Inputs

- **The DVD**: `7601.17514.101119-1850_x64fre_server_eval_en-us-GRMSXEVAL_EN_DVD.iso`
  (Windows Server 2008 R2 with SP1 integrated, evaluation, x64, sha256 in
  `iso.sha256`). Other build 7601 x64 DVDs work: the edition is picked by
  its name in `install.wim` (`-var image_name=...` for another one):

  | Image name | Edition | `--edition` |
  |---|---|---|
  | Windows Server 2008 R2 SERVERSTANDARD | Standard | `standard` |
  | Windows Server 2008 R2 SERVERENTERPRISE | Enterprise | `enterprise` |
  | Windows Server 2008 R2 SERVERDATACENTER | Datacenter | `datacenter` |
  | Windows Server 2008 R2 SERVERSTANDARDCORE | Standard (Server Core) | `standard-core` |
  | Windows Server 2008 R2 SERVERENTERPRISECORE | Enterprise (Server Core) | `enterprise-core` |
  | Windows Server 2008 R2 SERVERDATACENTERCORE | Datacenter (Server Core) | `datacenter-core` |

- **The packages** listed in `deps.sha256`, in one directory, under their
  original names. `scripts/build.sh` checks each one against its sha256.

  | Package | Source |
  |---|---|
  | The four updates (`windows6.1-kb*.msu`) | [Microsoft Update Catalog][catalog] (the SHA-1 is part of each file name) |
  | `virtio-win-0.1.221.iso` | [virtio-win archive][virtio]: its `2k8R2` drivers are used |
  | `qemu-ga-x64-100.0.0.0-3.el7ev.msi` | [QEMU guest agent archive][qga] (`qemu-ga-x64.msi` of 100.0.0, renamed): the agent proven on the Windows Server 2008 image; later agents need Windows 7 functions, which 2008 R2 has, but are not tried yet. The MSI is not signed, the pinned sha256 is the check |
  | `CloudbaseInitSetup_0_9_11_x64.msi` | [Cloudbase-Init 0.9.11][cbi]: the release proven on the Windows Server 2008 image |

- **Two root certificates**, in `setup/oic/`, from the Microsoft root
  distribution (`ctldl.windowsupdate.com/.../trustedr/en/<sha1>.crt`):
  VeriSign Class 3 Public Primary CA - G5
  (`4eb6d578499b1ccf5f581ead56be3d9b6744a5e5`) and Thawte Timestamping CA
  (`be36a4562fb2ee05dbb3d32323adf445084ed656`). The VirtIO drivers chain to
  them, and a Windows Server 2008 R2 without Internet access may not have them:
  without them it sees the packages as unsigned (`0x800b010a`). The public
  key of the G5 root is the one of the cross certificate in the catalogs.

## Build

```sh
git clone https://github.com/open-img-cloud/windows-server-2008-r2.git
cd windows-server-2008-r2

# Windows Server 2008 R2 SP1 Standard
scripts/build.sh --iso ~/iso/7601.17514.101119-1850_x64fre_server_eval_en-us-GRMSXEVAL_EN_DVD.iso \
  --deps ~/iso/deps-2008r2

# Datacenter, with the in-guest log in serial.log
scripts/build.sh --iso ~/iso/ws2008r2.iso --deps ~/iso/deps-2008r2 --edition datacenter \
  -- -var serial_log=$PWD/serial.log

# Assemble the setup CD and validate only (no KVM needed)
scripts/build.sh --iso ~/iso/ws2008r2.iso --deps ~/iso/deps-2008r2 --prepare-only
```

Boot test of the result: guest agent, hostname and password through an
OpenStack metadata server (`scripts/metadata-server.py`, reached by an
iptables redirect, so sudo is needed), the posted password decrypted with
the instance key and checked by a logon in the guest, C: extended to a
60 GB disk:

```sh
scripts/smoke.sh output/windows-server-2008-r2-standard-bios/windows-server-2008-r2-standard-bios.qcow2
```

## Upload to OpenStack Glance

```sh
openstack image create "Windows Server 2008 R2 SP1 Standard" \
  --disk-format qcow2 --container-format bare \
  --file output/windows-server-2008-r2-standard-bios/windows-server-2008-r2-standard-bios.qcow2 \
  --property os_type=windows --property os_distro=windows --property os_version=2008r2 \
  --property hw_firmware_type=bios --property hw_disk_bus=virtio \
  --property hw_qemu_guest_agent=yes --property hw_vif_model=virtio \
  --min-disk 40 --min-ram 2048
```

The flavor disk must be at least 40 GB. Get the Administrator password with
`nova get-password <server> <private key>` (the key pair must be RSA), or
pass one with the `admin_pass` metadata. Cloudbase-Init reads the metadata
API before a config drive: only that API can receive the generated
password. Without a metadata API, the first boot waits about a minute and a
half before it reads the config drive.

## Import into Proxmox VE

```sh
qm create 9009 --name ws2008r2-template --memory 4096 --cores 2 --ostype win7 \
  --scsihw virtio-scsi-single --net0 virtio,bridge=vmbr0 --agent enabled=1
qm set 9009 --virtio0 local-lvm:0,import-from=/path/windows-server-2008-r2-standard-bios.qcow2
qm set 9009 --ide2 local-lvm:cloudinit --boot order=virtio0
qm set 9009 --citype configdrive2 --ciuser Administrator --cipassword '<password>'
qm template 9009
```

## Known limits

- **Network configuration**: Cloudbase-Init 0.9.11 does not apply static
  network settings from the metadata on Windows; the image relies on DHCP
  (the OpenStack and Proxmox default).
- **No UEFI image yet**: only BIOS is built and tested.
- **No VSS freeze**: the guest agent is installed without its VSS
  provider, as on the Windows Server 2008 image, where its registration
  fails. `guest-fsfreeze-freeze` is
  not available, so snapshots of a running instance are crash consistent
  only.
- **No WinRM listener from Cloudbase-Init**: its WinRM plugins, which fail
  on 2008 (access denied), are left out here too; Remote Desktop is the remote
  access. Its licensing plugin is left out too: activation is done by the
  operator (`slmgr /skms <host>` then `slmgr /ato`).
- **No updates after January 2020**: Windows Update may no longer offer
  anything for this release.

## Validation and CI

`.github/workflows/lint.yml` runs on every pull request: `packer fmt`,
`packer validate` for every edition, rendering of `autounattend.xml`
checked by `xmllint`, `xmllint` on the sysprep answer file, Cloudbase-Init
configuration syntax, `bash -n` and `shellcheck`, Python syntax, the format
of the pinned files, and a check that no em dash slipped in.

`.github/workflows/build.yml` is a manual build on a GitHub-hosted runner
with KVM. It fetches the DVD and the packages pinned in `iso.sha256` and
`deps.sha256` from the project's private ISO vault, builds, checks the
in-guest log, boots the image once (`scripts/smoke.sh`), and stores the
image in another private bucket, `windows-server-2008-r2`. The image is never a workflow artifact, and
never published.

`.github/workflows/openstack-test.yml` is a manual test of a stored image
on a real OpenStack (Infomaniak Public Cloud, `scripts/ci/openstack-test.sh`):
private Glance image with the properties above, hostname from the Nova
metadata server, password readable with `nova get-password`, and an RDP
logon with it (a wrong one is refused). Everything it creates is deleted at
the end, and the password is masked in the logs.

## Repository layout

```
packer/
  windows.pkr.hcl            source and build (communicator none)
  variables.pkr.hcl          inputs, documented
  autounattend.xml.pkrtpl    Windows Setup answer file (Vista schema)
  virtio-serial.cfg          guest agent channel of the build VM (-readconfig)
setup/oic/
  start.cmd                  first logon: registers the setup task
  setup.cmd                  in-guest build, one stage per boot
  Unattend.xml               sysprep answer file
  cloudbase-init*.conf       Cloudbase-Init 0.9.11 configuration
  *-root.cer                 roots of the driver signatures (see below)
scripts/
  build.sh                   Linux entry point (assembles the setup CD)
  smoke.sh                   boot test of a built image (guest agent)
  ci/                        CI helpers (vault, screenshots, OpenStack test)
iso.sha256, deps.sha256      pinned inputs (sha256 and path in the vault)
```

## License

GPL-2.0 for the tooling in this repository. Windows, the updates, the
VirtIO drivers and Cloudbase-Init keep their own licenses.

[gvlk]: https://learn.microsoft.com/windows-server/get-started/kms-client-activation-keys
[ms-useterms]: https://www.microsoft.com/en-us/useterms
[catalog]: https://www.catalog.update.microsoft.com/
[virtio]: https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/archive-virtio/
[qga]: https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/archive-qemu-ga/qemu-ga-win-100.0.0.0-3.el7ev/
[cbi]: https://github.com/cloudbase/cloudbase-init/releases/tag/0.9.11
[packer]: https://developer.hashicorp.com/packer
