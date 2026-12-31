{ pkgs, ... }:
{
  name = "k3s-audit";

  nodes.machine = { lib, pkgs, ... }: {
    imports = [ ../modules/k3s-audit.nix ];
    virtualisation = { memorySize = 3072; cores = 4; diskSize = 4096; };
    environment.systemPackages = [ pkgs.jq pkgs.curl ];
    environment.variables.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
    services.k3s = {
      enable = true;
      role = "server";
      extraFlags = lib.mkAfter [
        "--disable-agent"
        "--secrets-encryption"
        "--disable=traefik,servicelb,metrics-server,local-storage,coredns"
        "--kube-apiserver-arg=audit-log-maxsize=1"
      ];
    };
  };

  testScript = ''
    audit_log = "/var/log/kubernetes/audit.log"

    def events(jq):
        return int(machine.succeed(f"cat /var/log/kubernetes/*.log | jq -c 'select({jq})' | wc -l"))

    machine.wait_for_unit("k3s.service")
    machine.wait_until_succeeds("k3s kubectl get --raw /readyz", timeout=120)
    machine.wait_until_succeeds("k3s kubectl -n default get serviceaccount default", timeout=60)

    with subtest("the log is readable for the journal group and nobody else"):
        assert machine.succeed(f"stat -c '%a %U %G' {audit_log}").strip() == "640 root systemd-journal"
        machine.succeed(f"setpriv --reuid 473 --regid 473 --groups 62 head -c1 {audit_log}")
        machine.fail(f"setpriv --reuid 473 --regid 473 --clear-groups head -c1 {audit_log}")

    with subtest("secrets are logged without their contents"):
        machine.succeed("k3s kubectl create secret generic probe --from-literal=k=hunter2-plain")
        machine.succeed("k3s kubectl get secret probe -o yaml")
        machine.succeed("k3s kubectl create token default >/dev/null")
        assert events('.objectRef.name=="probe" and .verb=="create"') == 1
        assert events('.objectRef.name=="probe" and .verb=="get"') >= 1
        assert events('.objectRef.subresource=="token" and .verb=="create"') >= 1
        machine.fail("grep -rE 'hunter2-plain|aHVudGVyMi1wbGFpbg|eyJhbGciOi' /var/log/kubernetes")
        assert events('.objectRef.resource=="secrets" and (has("requestObject") or has("responseObject"))') == 0

    with subtest("permission changes are logged with what they grant"):
        machine.succeed("k3s kubectl create clusterrolebinding probe --clusterrole=cluster-admin --serviceaccount=default:default")
        assert events('.objectRef.name=="probe" and .requestObject.roleRef.name=="cluster-admin"') == 1
        machine.succeed("k3s kubectl delete clusterrolebinding probe")

    with subtest("exec is logged although the pod does not exist"):
        machine.fail("k3s kubectl exec nothing -- true")
        machine.fail("k3s kubectl get --raw '/api/v1/namespaces/default/pods/nothing/exec?command=true'")
        assert events('.objectRef.name=="nothing" and .objectRef.subresource=="exec"') >= 1

    with subtest("denied and unauthenticated requests are logged, health checks are not"):
        machine.fail("k3s kubectl --as=system:serviceaccount:default:default get pods")
        machine.succeed("curl -sk https://127.0.0.1:6443/api/v1/nodes")
        machine.succeed("curl -sk https://127.0.0.1:6443/livez")
        assert events('.responseStatus.code==403 and .impersonatedUser.username=="system:serviceaccount:default:default"') >= 1
        assert events('.requestURI=="/api/v1/nodes" and .responseStatus.code==401') == 1
        assert events('.requestURI|startswith("/livez")') == 0

    with subtest("routine noise is dropped"):
        machine.succeed("k3s kubectl create deployment probe --image=example.invalid/probe:1")
        machine.wait_until_succeeds("k3s kubectl get deployment probe -o json | jq -e .status.observedGeneration", timeout=30)
        assert events('.objectRef.name=="probe" and .objectRef.resource=="deployments" and .verb=="create"') == 1
        assert events('.objectRef.subresource=="status" and (.user.username|startswith("system:serviceaccount:"))') == 0
        assert events('.objectRef.resource=="leases"') == 0
        assert events('.objectRef.resource=="events"') == 0

    with subtest("rotation keeps the permissions"):
        machine.succeed("seq 3000 | xargs -P8 -n200 sh -c 'for i; do echo \"url=https://127.0.0.1:6443/api/v1/nodes?i=$i\"; echo output=/dev/null; done | curl -sk -K -' _")
        machine.wait_until_succeeds("test $(ls /var/log/kubernetes | wc -l) -gt 1", timeout=20)
        assert machine.succeed(f"stat -c '%a %U %G' {audit_log}").strip() == "640 root systemd-journal"
        machine.succeed(f"setpriv --reuid 473 --regid 473 --groups 62 head -c1 {audit_log}")

    machine.copy_from_machine("/var/log/kubernetes")
  '';
}
