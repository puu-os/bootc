<!-- SPDX-License-Identifier: GPL-2.0-or-later -->
<!-- Copyright (C) Opinsys Oy 2026 -->

# Puu OS

Puu OS builds [bootc] images for x86-64 and ARM64 with K3s, Open WebUI,
and LiteLLM. Core is headless; GNOME includes a desktop. No inference model
is enabled by default.

## Build

Use GNU Make. For native builds, use Linux; see the [builder Dockerfile] for
host packages. On macOS, use `gmake` and add `PUU_CONTAINER=docker` or
`PUU_CONTAINER=container` for your installed container engine.

Run `make help` for targets and options and `make list` for boards. For an
unsigned x86-64 Core build:

```sh
make build BOARD=puu-core-x64 PUU_COSIGN_KEY_CMD=
```

By default, builds write `image.tar` (an OCI archive) and `image.manifest`
to `build/<BOARD>/images/`. GNOME builds also write `<BOARD>.iso`. Builds
do not publish images. To see the update image reference for a board, run
`make help BOARD=<BOARD>`.

Signing commands run on the host. The key command prints encrypted Cosign
or Sigstore PEM keys in signing order. The password command prints their
shared passphrase. Keep secrets out of the command text.

Board defconfigs are in [configs/], kernel configs in [linux/], and
Buildroot packages in [br2-external/]. The build copies only Git-tracked
[overlay/] files. For container builds, keep the overlay inside the workspace.

## Install

Write the GNOME ISO to a whole USB device, not a partition. This erases the
USB drive. Boot the live session and run `sudo puu-install`. The
[installer][puu-install] erases the selected installation disk.

## TPM and FIDO2

Use `tpm2sh` for TPM commands. To try experimental FIDO2 discovery, run
`sudo systemctl start tpm2cd-fido2.service`. From the active local session,
run `fido2-token -L`, then `fido2-token -I /dev/hidrawN` with the device path
listed for `tpm2cd FIDO2`.

The service is disabled by default. It cannot register credentials or sign.
Only the service needs access to `/dev/uhid`. Do not add login users to
`tpm2cd-uhid`: members can create arbitrary virtual input devices.

## License

[GPL-2.0-or-later](LICENSE). The [splash screen] is [CC BY-SA 4.0][cc].
The logo uses IBM Plex Mono ([OFL 1.1][ofl]).

[bootc]: https://bootc.dev/
[builder Dockerfile]: Dockerfile
[configs/]: configs/
[linux/]: linux/
[br2-external/]: br2-external/
[overlay/]: overlay/
[puu-install]: https://github.com/puu-os/install
[splash screen]: br2-external/board/puu/splash.png
[cc]: https://creativecommons.org/licenses/by-sa/4.0/
[ofl]: https://openfontlicense.org/open-font-license-official-text/
