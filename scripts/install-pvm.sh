#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
name=jamixir-pvm-0.1.0-Darwin_arm64
mkdir -p _build/pvm
cd _build/pvm
curl -fLSs --retry 3 "https://github.com/jamixir/jamixir-releases/releases/download/jamixir-pvm-0.1.0/$name.tar.gz" -o "$name.tar.gz"
echo "79c1defb530f6fea6337dfb6816085b3aec09ca7a93e9d30444b1f68e1111f94  $name.tar.gz" | shasum -a 256 -c -
tar xzf "$name.tar.gz"
