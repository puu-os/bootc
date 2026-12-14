<!-- SPDX-License-Identifier: GPL-2.0-or-later -->
<!-- Copyright (C) Opinsys Oy 2026 -->

# Puu OS bootc container

Puu OS is a bootc container operating system. It provides the means to create
your own images and the supply chain for OS updates using any standard OCI
container repository.

**NOTE:** This is a pre-release project i.e., backwards compatibility breaking
updates still happen commonly.

## Development

    make help

`make list` lists board defconfigs from `configs/`. Kernel configurations
live in `linux/`.

The root filesystem overlay defaults to `overlay/`. Set `OVERLAY=<dir>` to
select another Git-tracked overlay. Builds include working-tree edits to
tracked files, but exclude untracked files.

### SDK cache

Board builds select the SDK automatically. Use `make sdk-x86_64` or
`make sdk-aarch64` for one toolchain, or `make sdk` for both.

`SDK_CACHE_DIR` defaults to `~/.cache/buildroot-sdk`. Each `v1/<key>/` entry
contains a relocatable `sdk.tar.gz`, its SHA-256 checksum and `manifest.json`.
The key is the SHA-256 of the manifest. Builders lock each key and publish
complete entries by rename. Only share the cache with trusted builders.

The manifest records the Buildroot release and source digest, resolved SDK
configuration, recipe revision, `SOURCE_DATE_EPOCH`, `SDK_HOST_CFLAGS`
(default `-O2`) and builder platform and tool versions. Set toolchain options
in `sdk/*_defconfig`. The board, overlay, other architecture, workspace path
and job count do not affect the key.

For shared builds, pin the builder image and set `SDK_BUILDER_ID` to its
digest. To check reproducibility, compare archive checksums from clean builds
at the same path. Buildroot embeds the original SDK location.

The build verifies the archive and relocates it to `$(OUTPUT_DIR)/sdk/<key>/`.
Keep the cache outside `OUTPUT_DIR`. `make clean-sdk` removes only local SDKs
and scratch files.

`scripts/container-build.sh` stores the shared archives in `puu-cache` and
forwards `SDK_BUILDER_ID`, `SDK_HOST_CFLAGS` and `SOURCE_DATE_EPOCH` when set.

## Components

Puu OS builds on top of the following open source projects:

- [bootc](https://bootc.dev/)
- [Buildroot](https://buildroot.net)
- [composefs](https://www.cncf.io/projects/composefs/)
- [GNOME](https://www.gnome.org)
- [GStreamer](https://gstreamer.freedesktop.org)
- [K3s](https://k3s.io/)
- [KubeAI](https://www.kubeai.org)
- [Linux](https://kernel.org)
- [LiteLLM](https://www.litellm.ai)
- [PipeWire](https://pipewire.org)
- [Skopeo](https://skopeo.org)
- [systemd](https://systemd.io)
- [Unified Kernel Image
  (UKI)](https://uapi-group.org/specifications/specs/unified_kernel_image/)

## Services

| Service    | URL                     |
| ---------- | ------------------------|
| LiteLLM UI | http://api.puu.local/ui |
| OpenAI API | http://api.puu.local/v1 |
| Open WebUI | http://puu.local/       |
| Kubernetes | https://puu.local:6443  |

Services URLs are still very much due to constant change.

## LiteLLM

Store a master key in order to require credentials for every inference request and sign in to the LiteLLM UI (`admin`):

```sh
sudo systemd-creds encrypt --with-key=host - /etc/credstore.encrypted/litellm-master-key
sudo systemctl restart puu-k3s-addons.service
```

## Open WebUI

Open WebUI hides its login form until an administrator password is stored.
The first start with the password creates the administrator
`admin@puu.local`; later changes to the password take place in Open WebUI:

```sh
sudo systemd-creds encrypt --with-key=host - \
  /etc/credstore.encrypted/open-webui-admin-password
sudo systemctl restart puu-k3s-addons.service
```
## KubeAI models

No model is enabled by default. On a supported NVIDIA system, opt in to
Ternary Bonsai by applying the bundled manifest for the node's architecture:

```sh
# Choose amd64 or arm64 to match the NVIDIA node.
arch=amd64
sudo kubectl --kubeconfig=/var/lib/rancher/k3s/k3s.yaml apply -f \
  "/usr/share/puu/vllm/models/$arch/ternary-bonsai-2-27b.yaml"
```

In the LiteLLM Admin UI, add a model with public name
`ternary-bonsai-2-27b`, provider model `openai/ternary-bonsai-2-27b`, and API
base `http://kubeai.puu.svc.cluster.local/openai/v1`. KubeAI does not require
an upstream key; use a placeholder such as `unused` in LiteLLM's API key
field.

The model starts on the first inference request and scales back to zero
after five idle minutes. The first request can take longer while the image
and model weights download. To remove the model, delete its Kubernetes
`Model` in the `puu` namespace and remove its LiteLLM mapping.

## QSFP networking

On nodes with two QSFP ports, `puu-qsfp setup` creates the `puu-qsfp0`
NetworkManager bridge with spanning tree and configures K3s to use the bridge
address and interface. Use a different IPv4 address in the same subnet on each
node. Configure this before joining the cluster; changing a running node's
network can interrupt cluster traffic.

```sh
qsfp=/usr/libexec/puu/puu-qsfp
sudo "$qsfp" setup 172.30.0.1/24
"$qsfp" status
"$qsfp" wait --timeout 120
sudo systemctl restart k3s.service
```

Once the peer is configured, run `"$qsfp" check 172.30.0.2`.

`setup` auto-detects the ports. Use `--ports port1,port2` to choose them
explicitly and `--mtu` to set the bridge and member MTU. `status` prints the
address, ports, and carrier state. `wait` requires an IPv4 address and carrier
and defaults to 120 seconds. `check` also pings any peer addresses given.

To remove the bridge profiles and K3s override, run `sudo "$qsfp" rollback`
and restart `k3s.service` to apply the change.

## Toolbx

The default Fedora Toolbx image is outside the Puu image policy and its pull
is rejected. Use `toolbox create --image` with a Toolbx-compatible image from
the configured Puu namespace (`quay.io/puu` by default). Signed Puu builds
also require a trusted image signature.

## License

Puu OS bootc container is licensed under the GNU General Public License 2.0 or a
later version. Refer to [`LICENSE`](LICENSE) for details.

Artwork in [`br2-external/board/puu/splash.png`](br2-external/board/puu/splash.png) is licensed under the
[Creative Commons Attribution-ShareAlike 4.0 International License](https://creativecommons.org/licenses/by-sa/4.0/).

The Puu OS logo uses [IBM Plex Mono](https://github.com/IBM/plex), which
is licensed under the
[SIL Open Font License 1.1](https://openfontlicense.org/open-font-license-official-text/).
