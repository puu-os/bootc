// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2024-2026 Jarkko Sakkinen <jarkko@kernel.org>

// Split the command output into Skopeo keys and derive their verification keys.
package main

import (
	"bytes"
	"crypto"
	"encoding/pem"
	"fmt"
	"log"
	"os"
	"path/filepath"

	"github.com/sigstore/sigstore/pkg/cryptoutils"
)

func main() {
	log.SetFlags(0)
	if len(os.Args) != 3 {
		log.Fatal("usage: cosign-keys <signing directory> <public key directory>")
	}
	if err := os.Chdir(os.Args[1]); err != nil {
		log.Fatal(err)
	}
	password, err := os.ReadFile("passphrase")
	if err != nil {
		log.Fatal(err)
	}
	password = bytes.TrimSuffix(password, []byte("\n"))
	password = bytes.TrimSuffix(password, []byte("\r"))
	if bytes.ContainsAny(password, "\r\n") {
		log.Fatal("PUU_COSIGN_PASSWORD_CMD must print a single line")
	}
	pass := cryptoutils.StaticPasswordFunc(password)
	keys, err := os.ReadFile("keys")
	if err != nil {
		log.Fatal(err)
	}
	keys = bytes.TrimSpace(keys)
	for i := 0; ; i++ {
		block, rest := pem.Decode(keys)
		// pem.Decode skips malformed blocks before a valid one.
		if block == nil || !bytes.HasPrefix(keys, []byte("-----BEGIN ")) ||
			bytes.Count(keys[:len(keys)-len(rest)], []byte("-----BEGIN ")) != 1 ||
			(block.Type != "ENCRYPTED COSIGN PRIVATE KEY" && block.Type != "ENCRYPTED SIGSTORE PRIVATE KEY") {
			log.Fatal("PUU_COSIGN_KEY_CMD must print encrypted Cosign or Sigstore PEM keys")
		}
		key := pem.EncodeToMemory(block)
		private, err := cryptoutils.UnmarshalPEMToPrivateKey(key, pass)
		if err != nil {
			log.Fatalf("cannot load signing key %d: %v", i, err)
		}
		signer, ok := private.(crypto.Signer)
		if !ok {
			log.Fatal("not a signing key")
		}
		public, err := cryptoutils.MarshalPublicKeyToPEM(signer.Public())
		if err != nil {
			log.Fatal(err)
		}
		prefix := fmt.Sprintf("key-%d", i)
		if err := os.WriteFile(prefix+".private", key, 0600); err != nil {
			log.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(os.Args[2], prefix+".pub"), public, 0644); err != nil {
			log.Fatal(err)
		}
		keys = bytes.TrimSpace(rest)
		if len(keys) == 0 {
			break
		}
	}
}
