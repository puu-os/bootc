<!-- SPDX-License-Identifier: GPL-2.0-or-later -->
<!-- Copyright (C) Opinsys Oy 2026 -->

# Puu OS

Puu OS builds a [bootc] image and a bootable installer ISO for x86-64 and
ARM64. The image includes GNOME, K3s, Open WebUI, and LiteLLM. No inference
model is enabled by default.

## Build an image

On Linux, build an unsigned x86-64 image:

```sh
PUU_COSIGN_KEY_CMD= make build BOARD=puu_x64
```

Use `BOARD=puu_arm64` for ARM64. `make help` lists build options and
`make list` lists board configurations. The build writes the ISO, `image.tar`,
and `image.manifest` to `build/<BOARD>/images/`. `PUU_TARGET_IMGREF` sets the
update reference; it defaults to `quay.io/puu/puu:gnome`.

Set `PUU_COSIGN_KEY_CMD` to a host command that prints the encrypted Cosign
or Sigstore PEM keys in signing order. Set `PUU_COSIGN_PASSWORD_CMD` to a
host command that prints their shared passphrase if it is not empty. Keep
secrets out of the command text. Signed builds also write `image.signed/`
and the public keys in `cosign/`.

To build both unsigned images with Docker:

```sh
PUU_COSIGN_KEY_CMD= ./scripts/container-build.sh
```

## Boot and install

Write the ISO to a USB drive. Replace `/dev/sdX` with the whole USB device,
not a partition. **This erases the USB drive.**

```sh
make burn BOARD=puu_x64 DEVICE=/dev/sdX
```

The live image does not include [puu-install]. Boot from USB and run the
installer in the live session. It erases the selected drive and creates a
2 GiB EFI partition, a root partition containing `/var/home`, and optional
swap for hibernation. `systemd-homed` creates the first account on boot. See
the [installer layout] for details.

## Updates

Puu OS checks for updates on Mondays at midnight, with up to an hour of
delay. Missed checks run after boot. GNOME notifies you when an update is
staged; it takes effect at the next boot.

To check now:

```sh
sudo systemctl start puu-bootc-upgrade.service
bootc status
```

If the check fails, see `journalctl -u puu-bootc-upgrade.service`.

## Services

For a host named `puu.local`:

| Service        | Address                   |
| -------------- | ------------------------- |
| Open WebUI     | <http://puu.local/>       |
| LiteLLM admin  | <http://api.puu.local/ui> |
| Inference API  | <http://api.puu.local/v1> |
| Kubernetes API | <https://puu.local:6443>  |

Set a LiteLLM master key to require credentials for inference and enable
LiteLLM's `admin` login:

```sh
sudo systemd-creds encrypt --with-key=host - \
  /etc/credstore.encrypted/litellm-master-key
sudo systemctl restart puu-k3s-addons.service
```

Open WebUI hides its login form until an administrator password is set:

```sh
sudo systemd-creds encrypt --with-key=host - \
  /etc/credstore.encrypted/open-webui-admin-password
sudo systemctl restart puu-k3s-addons.service
```

The first start with that password creates `admin@puu.local`. Change the
password in Open WebUI after signing in.

### Inference

On a supported NVIDIA host, select `amd64` or `arm64` for the node and apply
its [Ternary Bonsai manifest]:

```sh
arch=amd64
sudo kubectl --kubeconfig=/var/lib/rancher/k3s/k3s.yaml apply -f \
  "/usr/share/puu/vllm/models/$arch/ternary-bonsai-2-27b.yaml"
```

Add a model in the LiteLLM admin UI:

- Public name: `ternary-bonsai-2-27b`
- Provider model: `openai/ternary-bonsai-2-27b`
- API base: `http://kubeai.puu.svc.cluster.local/openai/v1`
- API key: `unused`

KubeAI starts the model on the first request and stops it after five idle
minutes. To remove it, delete the `Model` in namespace `puu` and its LiteLLM
mapping.

### QSFP network

On nodes with two QSFP ports, set up the bridge before joining the cluster.
Use a different IPv4 address in the same subnet on each node:

```sh
qsfp=/usr/libexec/puu/puu-qsfp
sudo "$qsfp" setup 172.30.0.1/24
"$qsfp" status
"$qsfp" wait --timeout 120
sudo systemctl restart k3s.service
```

`setup` configures `puu-qsfp0` and sets the K3s interface and address. Use
`--ports port1,port2` to override port detection and `--mtu` to set the bridge
and port MTU. After setting up the peer, run `"$qsfp" check 172.30.0.2`.
To remove the bridge and K3s override, run `sudo "$qsfp" rollback` and
restart `k3s.service`.

### Toolbx

Use `toolbox create --image` with an image from the configured Puu namespace
(`quay.io/puu` by default). Image policy rejects the default Fedora Toolbx
image. Signed builds also require a trusted image signature.

## Customize the build

Board configurations are in [`configs/`], kernel configurations in
[`linux/`], and Buildroot packages in [`br2-external/`]. `OVERLAY=<dir>`
replaces the default [`overlay/`]. The build includes local changes to
tracked files; add new files to Git before building.

`make sdk-x86_64` and `make sdk-aarch64` prepare the board toolchains.
Native and container builds share `~/.cache/br2-sdk`. Set `SDK_CACHE_DIR`
to change it; only trusted builders should have write access. `make clean-sdk`
removes workspace copies and keeps the shared cache.

## License

The source is [GPL-2.0-or-later](LICENSE). The [splash screen] is licensed
under [CC BY-SA 4.0][cc]. The logo uses IBM Plex Mono ([OFL 1.1][ofl]).

[bootc]: https://bootc.dev/
[puu-install]: https://github.com/puu-os/install
[installer layout]: https://github.com/puu-os/install#installed-disk-layout
[Ternary Bonsai manifest]: overlay/usr/share/puu/vllm/models
[`configs/`]: configs
[`linux/`]: linux
[`br2-external/`]: br2-external
[`overlay/`]: overlay
[splash screen]: br2-external/board/puu/splash.png
[cc]: https://creativecommons.org/licenses/by-sa/4.0/
[ofl]: https://openfontlicense.org/open-font-license-official-text/
