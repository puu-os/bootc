<!-- SPDX-License-Identifier: GPL-2.0-or-later -->
<!-- Copyright (C) Opinsys Oy 2026 -->

<img src="artwork/puu-os.svg" width="300" alt="Puu OS">

[Build](#build) | [Install](#install) | [TPM and FIDO2](#tpm-and-fido2)

Puu OS uses Buildroot to create [bootc] images for x86-64 and ARM64. Core is
headless; GNOME includes a desktop. Both include K3s, Open WebUI and LiteLLM.
No inference model is enabled by default.

## Build

Use GNU Make. For native builds, use Linux; see the [builder Dockerfile] for
host packages. On macOS, use `gmake` and add `PUU_CONTAINER=docker` for Docker
or `PUU_CONTAINER=container` for Apple container.

For the default build, clone [br2-external] into `../br2-external`. Make sure
the clone contains the commit pinned in the [Makefile].

Run `make help` for targets and options, `make list` for boards and
`make help BOARD=<BOARD>` for the update image reference.

To build an unsigned x86-64 Core image:

```sh
make build BOARD=puu-core-x64 PUU_COSIGN_KEY_CMD=
```

By default, `build/<BOARD>/images/` contains `image.tar` (an OCI archive),
`image.manifest` and, for GNOME, `<BOARD>.iso`. Builds do not publish images.

### Build inputs

If you keep `br2-external` elsewhere, set `PUU_EXTERNAL_PATH` to its parent
directory. Use an absolute path or one relative to `bootc`.

To test a local commit, set `PUU_EXTERNAL_COMMIT_ID` to its full ID. Make
checks out the selected commit in `build/br2-external/<commit>/` and rejects
edits to that copy. Set `PUU_EXTERNAL_COMMIT_ID=` to use the working tree,
including uncommitted changes. Neither option requires a Git remote.

Container builds mount the source read-only. `configure`, `build` and
`flatpak-update` sync it to `build/<BOARD>/br2-external/`, excluding Git
metadata and removing stale files. Edit the source, not the board copy.
`lint` checks the source directly.

Board defconfigs are in [configs/], kernel configs in [linux/], and
Buildroot packages in [br2-external]. The build copies only Git-tracked
[overlay/] files. For container builds, keep the overlay inside the workspace.

### Signing

Signing commands run on the host. The key command prints encrypted Cosign
or Sigstore PEM keys in signing order. The password command prints their
shared passphrase. Keep secrets out of the command text.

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

[GPL-2.0-or-later](LICENSE). The [wordmark](ARTWORK.md) and [splash screen]
are © 2027 Jarkko Sakkinen ([CC BY-SA 4.0][cc]). IBM Plex Mono is
© 2017 IBM Corp. ([SIL OFL 1.1][ofl]).

[bootc]: https://bootc.dev/
[builder Dockerfile]: Dockerfile
[Makefile]: Makefile
[configs/]: configs/
[linux/]: linux/
[br2-external]: https://github.com/puu-os/br2-external
[overlay/]: overlay/
[puu-install]: https://github.com/puu-os/install
[splash screen]: https://github.com/puu-os/br2-external/blob/main/board/puu/splash.png
[cc]: https://creativecommons.org/licenses/by-sa/4.0/
[ofl]: artwork/OFL.txt
