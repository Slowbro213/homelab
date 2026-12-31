{ config, ... }:
let
  logDir = "/var/log/kubernetes";
  logFile = "${logDir}/audit.log";
  group = config.users.groups.systemd-journal.name;
in
{
  systemd.tmpfiles.rules = [
    "d ${logDir} 0750 root ${group} - -"
    "f ${logFile} 0640 root ${group} - -"
  ];

  services.k3s.extraFlags = map (arg: "--kube-apiserver-arg=${arg}") [
    "audit-policy-file=${../assets/k3s-audit-policy.yaml}"
    "audit-log-path=${logFile}"
    "audit-log-maxsize=100"
    "audit-log-maxbackup=5"
    "audit-log-maxage=7"
    "audit-log-truncate-enabled=true"
  ];
}
