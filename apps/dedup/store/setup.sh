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
echo setup-done
