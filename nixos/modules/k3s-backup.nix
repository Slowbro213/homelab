{ config, pkgs, ... }:
let
  textfileDir = "/var/lib/node-exporter-textfile";
  serverDir = "/var/lib/rancher/k3s/server";

  backup = pkgs.writeShellApplication {
    name = "k3s-backup";
    runtimeInputs = with pkgs; [ coreutils gnutar rclone sqlite zstd ];
    text = ''
      umask 077
      work=$(mktemp -d /var/tmp/k3s-backup.XXXXXX)
      trap 'rm -rf "$work"' EXIT

      sqlite3 -cmd '.timeout 60000' ${serverDir}/db/state.db "VACUUM INTO '$work/state.db'"
      check=$(sqlite3 "$work/state.db" 'PRAGMA quick_check')
      [ "$check" = ok ] || { echo "quick_check failed: $check" >&2; exit 1; }
      cp ${serverDir}/token "$work/token"

      archive="k3s-$(date -u +%Y%m%dT%H%M%SZ).tar.zst"
      tar --zstd -C "$work" -cf "$work/$archive" state.db token

      rclone copyto "$work/$archive" "r2:homelab-k3s/$archive"
      local_size=$(stat -c %s "$work/$archive")
      remote_size=$(rclone lsf --format s "r2:homelab-k3s/$archive")
      [ "$local_size" = "$remote_size" ] || { echo "size mismatch: $local_size local, $remote_size in R2" >&2; exit 1; }

      metric=$(mktemp ${textfileDir}/.k3s_backup.XXXXXX)
      cat > "$metric" <<EOF
      # HELP k3s_datastore_backup_last_success_timestamp_seconds Time of the last verified k3s datastore upload to R2.
      # TYPE k3s_datastore_backup_last_success_timestamp_seconds gauge
      k3s_datastore_backup_last_success_timestamp_seconds $(date +%s)
      EOF
      chmod 0644 "$metric"
      mv "$metric" ${textfileDir}/k3s_backup.prom
      echo "uploaded $archive ($local_size bytes)"
    '';
  };
in
{
  systemd.tmpfiles.rules = [ "d ${textfileDir} 0755 root root - -" ];

  sops.templates."k3s-backup.env".content = ''
    RCLONE_CONFIG=/dev/null
    RCLONE_CONFIG_R2_TYPE=s3
    RCLONE_CONFIG_R2_PROVIDER=Cloudflare
    RCLONE_CONFIG_R2_REGION=auto
    RCLONE_CONFIG_R2_ENDPOINT=https://78672f558d5cdf011519e9dc5f777314.r2.cloudflarestorage.com
    RCLONE_CONFIG_R2_ACCESS_KEY_ID=${config.sops.placeholder."r2-backup/access-key-id"}
    RCLONE_CONFIG_R2_SECRET_ACCESS_KEY=${config.sops.placeholder."r2-backup/secret-access-key"}
    RCLONE_S3_NO_CHECK_BUCKET=true
  '';

  systemd.services.k3s-backup = {
    description = "Upload the k3s datastore to R2";
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    startLimitIntervalSec = 86400;
    startLimitBurst = 5;
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${backup}/bin/k3s-backup";
      EnvironmentFile = config.sops.templates."k3s-backup.env".path;
      Restart = "on-failure";
      RestartSec = "15min";
      Nice = 10;
      IOSchedulingClass = "idle";
      PrivateTmp = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      NoNewPrivileges = true;
      ReadWritePaths = [ textfileDir "${serverDir}/db" ];
    };
  };

  systemd.timers.k3s-backup = {
    description = "Weekly k3s datastore backup";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "Sun *-*-* 04:00:00 UTC";
      Persistent = true;
    };
  };
}
