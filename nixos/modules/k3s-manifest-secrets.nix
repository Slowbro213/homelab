{ config, lib, pkgs, ... }:
let
  placeholder = config.sops.placeholder;
  r2Endpoint = "https://78672f558d5cdf011519e9dc5f777314.r2.cloudflarestorage.com";

  manifests = {
    vault-kms-credentials = ''
      apiVersion: v1
      kind: Secret
      metadata:
        name: vault-kms-credentials
        namespace: vault
      type: Opaque
      stringData:
        AWS_ACCESS_KEY_ID: "${placeholder."vault-kms/access-key-id"}"
        AWS_SECRET_ACCESS_KEY: "${placeholder."vault-kms/secret-access-key"}"
    '';

    longhorn-backup-credential = ''
      apiVersion: v1
      kind: Secret
      metadata:
        name: longhorn-backup-credential
        namespace: longhorn-system
      type: Opaque
      stringData:
        AWS_ACCESS_KEY_ID: "${placeholder."r2-backup/access-key-id"}"
        AWS_SECRET_ACCESS_KEY: "${placeholder."r2-backup/secret-access-key"}"
        AWS_ENDPOINTS: "${r2Endpoint}"
        VIRTUAL_HOSTED_STYLE: "false"
    '';

    velero-r2-credentials = ''
      apiVersion: v1
      kind: Secret
      metadata:
        name: velero-r2-credentials
        namespace: velero
      type: Opaque
      stringData:
        cloud: |
          [default]
          aws_access_key_id=${placeholder."r2-backup/access-key-id"}
          aws_secret_access_key=${placeholder."r2-backup/secret-access-key"}
    '';
  };
in
{
  sops.secrets = {
    "vault-kms/access-key-id".sopsFile = ../secrets/vault-kms.yaml;
    "vault-kms/secret-access-key".sopsFile = ../secrets/vault-kms.yaml;
    "r2-backup/access-key-id".sopsFile = ../secrets/r2-backup.yaml;
    "r2-backup/secret-access-key".sopsFile = ../secrets/r2-backup.yaml;
  };

  sops.templates = lib.mapAttrs' (name: content:
    lib.nameValuePair "${name}.yaml" {
      inherit content;
      restartUnits = [ "k3s-manifest-refresh-${name}.service" ];
    }) manifests;

  services.k3s.manifests = lib.mapAttrs (name: _: {
    source = config.sops.templates."${name}.yaml".path;
  }) manifests;

  systemd.services = lib.mapAttrs' (name: _:
    lib.nameValuePair "k3s-manifest-refresh-${name}" {
      description = "Make k3s re-read the ${name} manifest";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${pkgs.coreutils}/bin/touch -h /var/lib/rancher/k3s/server/manifests/${name}.yaml";
      };
    }) manifests;
}
