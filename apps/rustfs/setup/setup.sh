#!/bin/sh
set -eu
export RC_HOST_local="http://$ROOT_ACCESS_KEY:$ROOT_SECRET_KEY@rustfs-svc.rustfs.svc.cluster.local:9000"
for b in zot loki; do
  rc mb "local/$b" --ignore-existing
  rc bucket encryption set "local/$b" --mode sse-s3
  sed "s/BUCKET/$b/" /setup/policy.json > "/tmp/$b.json"
  rc admin policy create local "$b" "/tmp/$b.json"
done
rc admin user add local zot "$ZOT_SECRET_KEY"
rc admin user add local loki "$LOKI_SECRET_KEY"
rc admin policy attach local zot --user zot
rc admin policy attach local loki --user loki
echo setup-done
