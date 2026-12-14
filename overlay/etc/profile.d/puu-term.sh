#!/bin/sh

# SPDX-License-Identifier: GPL-2.0-or-later

case "${TERM:-}" in
""|dumb|unknown)
  if [ -t 0 ]; then
    export TERM=linux
  fi
  ;;
esac
