{ modulesPath, pkgs, ... }:
{
  imports = [ "${modulesPath}/virtualisation/qemu-vm.nix" ];

  system.stateVersion = "26.05";
  networking.hostName = "restore-test";
  networking.firewall.enable = false;
  networking.enableIPv6 = false;
  networking.nameservers = [ "1.1.1.1" ];
  networking.dhcpcd.extraConfig = "nohook resolv.conf";
  networking.hosts."10.0.2.15" = [ "registry.gentoo.lan" "rustfs.gentoo.lan" "sso.gentoo.lan" ];

  virtualisation = {
    graphics = false;
    cores = 8;
    memorySize = 14336;
    diskSize = 160 * 1024;
    forwardPorts = [ { from = "host"; host.port = 2222; guest.port = 22; } ];
    sharedDirectories.restore = {
      source = "$RESTORE_SHARE";
      target = "/restore";
    };
  };

  services.openssh = {
    enable = true;
    authorizedKeysFiles = [ "/restore/ssh.pub" ];
    settings = {
      PasswordAuthentication = false;
      PermitRootLogin = "prohibit-password";
      StrictModes = false;
    };
  };

  services.k3s = {
    enable = true;
    role = "server";
    extraFlags = [
      "--node-name=cachyos"
      "--write-kubeconfig-mode=0644"
      "--node-label=node.longhorn.io/create-default-disk=true"
      "--secrets-encryption"
    ];
  };

  services.openiscsi = {
    enable = true;
    name = "iqn.2020-01.io.homelab:restore-test";
  };
  boot.kernelModules = [ "iscsi_tcp" "br_netfilter" "overlay" "dm_crypt" ];
  boot.supportedFilesystems = [ "nfs" ];
  systemd.tmpfiles.rules = [
    "d /usr/local/bin 0755 root root - -"
    "d /usr/local/sbin 0755 root root - -"
    "L+ /usr/local/bin/iscsiadm - - - - /run/current-system/sw/bin/iscsiadm"
    "L+ /usr/local/sbin/iscsiadm - - - - /run/current-system/sw/bin/iscsiadm"
    "L+ /usr/local/bin/fstrim - - - - /run/current-system/sw/bin/fstrim"
    "L+ /usr/local/sbin/fstrim - - - - /run/current-system/sw/bin/fstrim"
  ];

  systemd.services.backup-copy = {
    wantedBy = [ "multi-user.target" ];
    unitConfig.RequiresMountsFor = "/restore";
    path = [ pkgs.rclone ];
    script = ''
      mkdir -p /var/lib/s3
      rclone copy /restore/r2 /var/lib/s3 --transfers 16
      exec rclone serve s3 /var/lib/s3 --addr 10.0.2.15:9000 --auth-key restore-test,restore-test --vfs-cache-mode writes --cache-dir /var/cache/rclone
    '';
  };

  environment.variables.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
  environment.systemPackages = with pkgs; [
    cryptsetup git jq kubernetes-helm nfs-utils openiscsi rclone skopeo sqlite vault-bin zstd
  ];
  nixpkgs.config.allowUnfree = true;
}
