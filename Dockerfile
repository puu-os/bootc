# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026

FROM debian:trixie-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979

ARG DEBIAN_FRONTEND=noninteractive

RUN apt-get -o APT::Retries=3 update \
    && apt-get -o APT::Retries=3 install -y --no-install-recommends \
        bc \
        build-essential \
        bzip2 \
        ca-certificates \
        cmake \
        cpio \
        curl \
        file \
        flatpak \
        gawk \
        git \
        gosu \
        itstool \
        locales \
        openssh-client \
        patch \
        perl \
        python3 \
        rsync \
        shellcheck \
        unzip \
        wget \
        xxd \
        xz-utils \
        zstd \
    && sed -i 's/^# *\(en_US.UTF-8 UTF-8\)$/\1/' /etc/locale.gen \
    && locale-gen \
    && rm -rf /var/lib/apt/lists/*

ENV HOME=/cache \
    LC_ALL=en_US.UTF-8

COPY --chmod=0755 scripts/container-entrypoint.sh /usr/local/bin/container-entrypoint

WORKDIR /workspace

CMD ["/usr/local/bin/container-entrypoint"]
