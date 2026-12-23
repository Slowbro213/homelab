#!/bin/sh
set -eu
export RC_HOST_local="http://$RUSTFS_ACCESS_KEY:$RUSTFS_SECRET_KEY@store:9000"
bucket=dedup-demo

rc bucket create "local/$bucket" --ignore-existing
# A day of uploads is at most 300 MB. This only bounds what a mistake could fill.
rc bucket quota set "local/$bucket" 1GB
rc bucket cors set "local/$bucket" /setup/cors.xml
# The demo deletes a visitor's photos itself. This catches what a crash left behind.
rc bucket lifecycle rule import "local/$bucket" /setup/expiry.json

rc admin policy create local "$bucket" /setup/policy.json
rc admin user add local "$bucket" "$PLATFORM_SECRET_KEY"
rc admin policy attach local "$bucket" --user "$bucket"
# RustFS refuses the first write after a bucket gets its quota, so that write is made here.
# It also shows that the store works before a visitor needs it.
echo ready > /tmp/ready
tries=0
until rc object copy /tmp/ready "local/$bucket/setup/ready"; do
  tries=$((tries + 1))
  [ "$tries" -lt 5 ] || exit 1
  sleep 2
done
rc object remove "local/$bucket/setup/ready"
echo setup-done
