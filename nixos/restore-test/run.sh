#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
export RESTORE_SHARE=${1:?usage: run.sh <directory holding r2/ and ssh.pub>}
export NIX_DISK_IMAGE=$RESTORE_SHARE/../vm.qcow2
export HERE=$here
vm=$(nix build --no-link --print-out-paths "$here/..#nixosConfigurations.restore-test.config.system.build.vm")
export VM=$vm
exec nix shell nixpkgs#passt nixpkgs#nftables -c \
  pasta --config-net --no-map-gw -t 127.0.0.1/2222:2222 -u none -T none -U none -- \
  bash -c 'nft -f "$HERE/fw.nft" && exec "$VM"/bin/run-restore-test-vm'
