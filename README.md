<!-- SPDX-License-Identifier: GPL-2.0-or-later -->
<!-- Copyright (C) Opinsys Oy 2026 -->

# Puu OS

Puu OS uses [bootc](https://bootc.dev/) to install and update Linux from an
OCI container registry. You can build an image with your own packages and
configuration and publish it to your registry.

The default image includes a [GNOME](https://www.gnome.org/) desktop and a
[K3s](https://k3s.io/) cluster. [KubeAI](https://www.kubeai.org/) serves
models to Open WebUI and OpenAI-compatible clients through LiteLLM. No model
is enabled by default.

Puu OS is in development. Updates may break compatibility.

## Build

On Linux, build an unsigned image for an x86-64 machine:

    PUU_COSIGN_KEY_CMD= make build BOARD=puu_x64

For ARM64, use `BOARD=puu_arm64` instead. `PUU_COSIGN_KEY_CMD` must be set.
Leave it empty for an unsigned build. To sign, replace `PUU_COSIGN_KEYS`
with a command that prints one or more encrypted Cosign or Sigstore PEM
keys in signing order. For example:

    export PUU_COSIGN_KEY_CMD='cat "$HOME/.keys/old.key" "$HOME/.keys/new.key"'
    make build BOARD=puu_x64

The passphrase defaults to empty. If the keys share a nonempty passphrase,
replace `PUU_COSIGN_PASSWORD` with `PUU_COSIGN_PASSWORD_CMD`, a command
that prints the passphrase on one line. Both commands run in Bash on the
host, including for container builds. Do not put secrets in command text.

`PUU_TARGET_IMGREF` defaults to `quay.io/puu/puu:gnome`.

The build writes the live ISO, the OCI archive `image.tar` and its metadata
`image.manifest` to `build/<BOARD>/images/`. Signed builds also write the
signed image to `image.signed/` and the public keys to `cosign/`.
The x64 board uses `linux/amd64` for OCI images and `amd64` for Kubernetes.

To build both images in Docker, run:

    PUU_COSIGN_KEY_CMD= ./scripts/container-build.sh

The container runs in the background. It copies each board's images to
`build/` and mounts the host SDK cache. Other caches stay in `puu-cache`.

## Boot

To write the existing ISO to a USB drive, replace `/dev/sdX` with the whole
drive. This **overwrites its contents**. Boot the target machine from the
USB drive when the command finishes.

    make burn BOARD=puu_x64 DEVICE=/dev/sdX

## Services

For a host named `puu.local`, the service addresses are:

- Open WebUI: <http://puu.local/>
- LiteLLM administration: <http://api.puu.local/ui>
- OpenAI-compatible API: <http://api.puu.local/v1>
- Kubernetes API: <https://puu.local:6443>

To require credentials for inference requests and sign in to LiteLLM as
`admin`, store a master key on the host:

```sh
sudo systemd-creds encrypt --with-key=host - \
  /etc/credstore.encrypted/litellm-master-key
sudo systemctl restart puu-k3s-addons.service
```

Open WebUI hides the login form until you set an administrator password:

```sh
sudo systemd-creds encrypt --with-key=host - \
  /etc/credstore.encrypted/open-webui-admin-password
sudo systemctl restart puu-k3s-addons.service
```

The first start with this password creates `admin@puu.local`. Change the
password in Open WebUI after that.

## Models

On a supported NVIDIA system, choose `amd64` or `arm64` to match the node and
apply the [Ternary Bonsai manifest](overlay/usr/share/puu/vllm/models):

```sh
arch=amd64
sudo kubectl --kubeconfig=/var/lib/rancher/k3s/k3s.yaml apply -f \
  "/usr/share/puu/vllm/models/$arch/ternary-bonsai-2-27b.yaml"
```

In the LiteLLM admin UI, add a model with these settings:

- Public name: `ternary-bonsai-2-27b`
- Provider model: `openai/ternary-bonsai-2-27b`
- API base: `http://kubeai.puu.svc.cluster.local/openai/v1`
- API key: `unused` (KubeAI does not require an upstream key)

The first request starts the model and may take longer while KubeAI downloads
the image and weights. KubeAI stops the model after five idle minutes. To
remove it, delete the `Model` in the `puu` namespace and its LiteLLM mapping.

## QSFP networking

On nodes with two QSFP ports, configure the network before joining the
cluster. Changing it later can interrupt cluster traffic. Give each node a
different IPv4 address in the same subnet.

```sh
qsfp=/usr/libexec/puu/puu-qsfp
sudo "$qsfp" setup 172.30.0.1/24
"$qsfp" status
"$qsfp" wait --timeout 120
sudo systemctl restart k3s.service
```

`setup` detects the ports, creates the `puu-qsfp0` NetworkManager bridge with
spanning tree enabled and tells K3s to use the bridge address and interface.
Use `--ports port1,port2` to select the ports or `--mtu` to set the MTU on the
bridge and both ports.

`status` shows the address, ports and carrier state. `wait` waits for an IPv4
address and carrier. Once the peer is ready, run `"$qsfp" check 172.30.0.2`
to test connectivity. To remove the bridge profiles and K3s override, run
`sudo "$qsfp" rollback` and restart `k3s.service`.

## Toolbx

The image policy rejects the default Fedora Toolbx image. Instead, use
`toolbox create --image` with a compatible image from the configured Puu
namespace (`quay.io/puu` by default). Signed builds also require a trusted
image signature.

## Configuration

`make list` shows the boards in [configs](configs). The [linux](linux)
directory holds their kernel configurations. [Buildroot](https://buildroot.org/)
packages and board files live in [br2-external](br2-external).

Set `OVERLAY=<dir>` to replace the default [root filesystem overlay](overlay).
The build includes working tree changes to tracked files. Add new files to
Git before building or they will be left out.

## SDK cache

Each board selects its [toolchain](br2-sdk/configs) automatically. Run
`make sdk-x86_64` or `make sdk-aarch64` to prepare one, or `make sdk` for both.
Both SDKs include GCC, LLVM, Clang and LLD. Board builds use GCC by default.

Native and container builds share `~/.cache/br2-sdk` by default. It contains
Buildroot sources and package downloads in `download/buildroot/`, compiler
results in `ccache/`, and relocatable SDK archives in `v1/<key>/`. Set
`SDK_CACHE_DIR` to use another directory outside `OUTPUT_DIR`. Only trusted
builders should have write access.

The `tpmdd` toolchain vendor matches the shared SDK, not the image name.
The build verifies the archive digest and relocates a workspace copy into
`build/br2-sdk/`. `make clean-sdk` removes only those local copies.

The cache key is the SHA-256 digest of `manifest.json`. The
[manifest](br2-sdk/scripts/sdk-state.py) records the Buildroot source, toolchain
configuration, recipe revision, host platform and tools, `SDK_HOST_CFLAGS`
(default `-O2`), `SOURCE_DATE_EPOCH` and `SDK_BUILDER_ID`. Changing the
overlay or job count leaves the key intact.

For builds on multiple hosts, pin the builder image and set `SDK_BUILDER_ID`
to its digest. To check reproducibility, compare archive checksums from clean
builds at the same path. Buildroot embeds the original SDK location.

## License

Puu OS is licensed under the [GNU General Public License](LICENSE), version 2
or later. The [splash screen](br2-external/board/puu/splash.png) is licensed
under [Creative Commons Attribution-ShareAlike 4.0 International][cc]. The
logo uses [IBM Plex Mono](https://github.com/IBM/plex), licensed under the
[SIL Open Font License 1.1][ofl].

[cc]: https://creativecommons.org/licenses/by-sa/4.0/
[ofl]: https://openfontlicense.org/open-font-license-official-text/
