# Tumpel installer

The installer turns an x86_64 machine with KVM into a tumpel host. It installs the packages the host needs, creates the user that runs the supervisor, downloads the `tumpel-supervisor` release from [tumpel/supervisor](https://github.com/tumpel/supervisor), checks its sha256 and runs `tumpel-supervisor install` as that user. Enrolment is a separate step after the install, because an enrolment token expires in ten minutes.

The host needs an x86_64 CPU with `/dev/kvm`, systemd with cgroup v2, and outbound HTTPS.

## Install from a Ventoy stick

The stick installs Debian 12 without questions, erases one disk and prepares the host on its first boot.

1. Install [Ventoy](https://www.ventoy.net) on a USB stick.
2. Download `preseed.cfg` and `ventoy.json` from the [latest release](https://github.com/tumpel/installer/releases/latest).
3. Edit every line marked `FILL IN` in `preseed.cfg`: the host name, the user, the password hash, the SSH public key and the disk to erase. Run `openssl passwd -6` to make the password hash.
4. Copy `ventoy.json` and `preseed.cfg` to the `/ventoy` folder on the stick.
5. Copy a Debian 12 amd64 netinst ISO to the `/tumpel` folder on the stick.
6. Boot the machine from the stick and choose the ISO. The machine installs Debian and reboots.

On the first boot, `tumpel-firstboot.service` runs the installer once the network is up. The service disables itself when the install succeeds, and it runs again on the next boot when the install fails. Read its log with `journalctl -u tumpel-firstboot`.

## Install on an existing Linux machine

The installer runs on a minimal Debian 12 or Ubuntu machine. Run it as root:

```sh
curl -fsSL https://github.com/tumpel/installer/releases/latest/download/install.sh | sh -s -- --user tumpel
```

The installer creates the `tumpel` user if the machine lacks one. Add `--version 0.3.0-rc.12` to install a release candidate instead of the latest stable release. You can run the installer again on a host it already prepared.

## Enrol the host

Mint a token on your own machine and enrol the host over SSH as the supervisor user:

```sh
tumpel host mint-token --expires-in 600 | ssh tumpel@<host> '.local/bin/tumpel-supervisor enrol --endpoint <control plane url> --token-file - && systemctl --user restart tumpel-supervisor'
```

The control plane then lists the host, and the host updates itself to the supervisor release its stage pins.
