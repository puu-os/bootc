<!-- SPDX-License-Identifier: GPL-2.0-or-later -->
<!-- Copyright (C) Opinsys Oy 2026 -->

# Puu OS

Puu OS builds a [bootc] image and a bootable installer ISO for x86-64 and
ARM64. The image includes GNOME, K3s, Open WebUI, and LiteLLM. No inference
model is enabled by default.

## Build

Run `make help` for targets and options, or `make list` for boards. On
macOS, use `gmake` in place of `make`.

Every build writes the OCI archive `image.tar` and `image.manifest` to
`build/<BOARD>/images/`.
The build does not publish images. Run `make help BOARD=<BOARD>` to see the
update image reference.

Signing commands run on the host. The key command prints encrypted Cosign
or Sigstore PEM keys in signing order. The password command prints their
shared passphrase. Keep secrets out of the command text.

To build both unsigned images with Docker:

```sh
PUU_COSIGN_KEY_CMD= ./scripts/container-build.sh
```

Board defconfigs are in [configs/], kernel configs in [linux/], and
Buildroot packages in [br2-external/]. The build copies only Git-tracked
files from the [overlay/].

## Install

Write the GNOME ISO to a whole USB device, not a partition. Writing the
ISO erases the USB drive. Boot the live session and run [puu-install],
which is not bundled. The installer erases the selected installation disk.

## License

[GPL-2.0-or-later](LICENSE). The [splash screen] is [CC BY-SA 4.0][cc].
The logo uses IBM Plex Mono ([OFL 1.1][ofl]).

[bootc]: https://bootc.dev/
[configs/]: configs/
[linux/]: linux/
[br2-external/]: br2-external/
[overlay/]: overlay/
[puu-install]: https://github.com/puu-os/install
[splash screen]: br2-external/board/puu/splash.png
[cc]: https://creativecommons.org/licenses/by-sa/4.0/
[ofl]: https://openfontlicense.org/open-font-license-official-text/
