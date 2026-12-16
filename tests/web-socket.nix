# Serves the web UI on the unix socket systemd creates for it (services.rakazo.server.webSocketPath),
# in a VM: systemd makes the socket with its owner, group and mode, passes it to the web unit, and
# no web port is opened. The web bundle is a stand-in and only the web unit runs, so the API,
# worker and migration are not involved. native-stack runs the real app over the TCP port.
{
  testers,
  runCommand,
  nixosModules,
}:
let
  # A package whose web tree is what the web unit needs: the bundle it imports and the folders
  # it names. The bundle answers `ok` to any request.
  stub = runCommand "rakazo-server-stub" { } ''
    mkdir -p $out/apps/web/dist-server $out/apps/web/asset-archive
    cat >$out/apps/web/dist-server/index.js <<'JS'
    import http from "node:http";
    export function createWebServer() {
      return http.createServer((req, res) => res.end("ok " + req.socket.remoteAddress + "\n"));
    }
    JS
  '';
in
testers.runNixOSTest {
  name = "rakazo-web-socket";

  nodes.machine =
    { lib, ... }:
    {
      imports = [
        nixosModules.server
        ./support/test-secrets.nix
      ];
      virtualisation = {
        memorySize = 2048;
        cores = 2;
        diskSize = 2048;
      };
      services.rakazo.server = {
        enable = true;
        computers.provider = "none";
        package = stub;
        webSocketPath = "/run/rakazo-web/web.sock";
        cloudflare = {
          enable = true;
          tunnel = "example";
          credentialsFile = "/run/secrets/cloudflared.json";
          hostname = "rakazo.example.com";
        };
      };
      # Only the web unit runs. Its requirement on the API, and the API's own units, are left out.
      systemd.targets.rakazo.wants = lib.mkForce [ "rakazo-web.service" ];
      systemd.services.rakazo-web = {
        requires = lib.mkForce [ "rakazo-web.socket" ];
        after = lib.mkForce [ "rakazo-web.socket" ];
      };
      # The tunnel's connector is checked through its unit's settings, not by running it.
      systemd.services."cloudflared-tunnel-example".wantedBy = lib.mkForce [ ];
    };

  testScript = ''
    machine.wait_for_unit("rakazo-web.socket", timeout=120)
    machine.wait_for_unit("rakazo-web.service", timeout=300)
    machine.wait_for_unit("rakazo.target", timeout=60)

    with subtest("the directory rule creates a missing directory, and leaves an existing one's owner and mode alone"):
        machine.succeed("install -d -m 0700 -o nobody /run/existing-dir")
        machine.succeed(
            "printf '%s\\n' 'd /run/existing-dir :0750 :rakazo-web :rakazo-web -'"
            " 'd /run/missing-dir :0750 :rakazo-web :rakazo-web -' > /run/rule-check.conf"
        )
        machine.succeed("systemd-tmpfiles --create /run/rule-check.conf")
        assert machine.succeed("stat -c '%a %U' /run/existing-dir").strip() == "700 nobody"
        assert machine.succeed("stat -c '%a %U %G' /run/missing-dir").strip() == "750 rakazo-web rakazo-web"

    with subtest("systemd creates the socket for the web group, and the directory is the web user's"):
        assert machine.succeed("stat -c '%a %U %G' /run/rakazo-web/web.sock").strip() == "660 rakazo-web rakazo-web"
        assert machine.succeed("stat -c '%a %U %G' /run/rakazo-web").strip() == "750 rakazo-web rakazo-web"
        machine.succeed("systemctl show -P Listen rakazo-web.socket | grep -q /run/rakazo-web/web.sock")

    with subtest("the web unit is socket-activated, on the socket it was passed"):
        pid = machine.succeed("systemctl show -P MainPID rakazo-web").strip()
        env = machine.succeed(f"tr '\\0' '\\n' < /proc/{pid}/environ").split()
        assert f"LISTEN_PID={pid}" in env and "LISTEN_FDS=1" in env, env
        machine.wait_until_succeeds(
            "journalctl -u rakazo-web | grep -q 'Web listening on the socket systemd passed in'", timeout=60
        )

    with subtest("the socket answers, and no web port is open"):
        machine.succeed("curl -fsS --unix-socket /run/rakazo-web/web.sock http://127.0.0.1/ | grep -qx 'ok 127.0.0.1'")
        machine.fail("curl -fsS --max-time 5 http://127.0.0.1:5173/")
        machine.fail("ss -Htln 'sport = :5173' | grep -q .")

    with subtest("a user outside the web group cannot reach it"):
        machine.fail("runuser -u nobody -- curl -fsS --unix-socket /run/rakazo-web/web.sock http://127.0.0.1/")
        machine.succeed("runuser -u rakazo-web -- curl -fsS --unix-socket /run/rakazo-web/web.sock http://127.0.0.1/")

    with subtest("the tunnel's connector joins the web group, and a dynamic user in it reaches the socket"):
        groups = machine.succeed("systemctl show -P SupplementaryGroups cloudflared-tunnel-example").split()
        assert "rakazo-web" in groups, groups
        machine.succeed(
            "systemd-run --wait --collect -p DynamicUser=yes -p SupplementaryGroups=rakazo-web"
            " -- curl -fsS --unix-socket /run/rakazo-web/web.sock http://127.0.0.1/"
        )

    with subtest("the web unit restarts without the socket being recreated"):
        inode = machine.succeed("stat -c %i /run/rakazo-web/web.sock").strip()
        machine.succeed("systemctl restart rakazo-web.service", timeout=300)
        machine.wait_for_unit("rakazo-web.service", timeout=300)
        assert machine.succeed("stat -c %i /run/rakazo-web/web.sock").strip() == inode
        machine.succeed("curl -fsS --unix-socket /run/rakazo-web/web.sock http://127.0.0.1/ | grep -qx 'ok 127.0.0.1'")

    with subtest("a request made while the web unit is down waits for it, instead of being refused"):
        machine.succeed("systemctl stop rakazo-web.service", timeout=120)
        machine.succeed(
            "(curl -fsS --max-time 120 --unix-socket /run/rakazo-web/web.sock http://127.0.0.1/"
            " >/tmp/queued.out 2>&1; echo $? >/tmp/queued.rc) >/dev/null 2>&1 &"
        )
        machine.sleep(3)
        machine.succeed("systemctl start rakazo-web.service", timeout=300)
        machine.wait_until_succeeds("test -s /tmp/queued.rc", timeout=120)
        machine.succeed("test \"$(cat /tmp/queued.rc)\" = 0 && grep -qx 'ok 127.0.0.1' /tmp/queued.out")

    with subtest("a stopped web unit is started again by the next request, so the socket is what holds the UI down"):
        machine.succeed("systemctl stop rakazo-web.service", timeout=120)
        machine.succeed(
            "curl -fsS --max-time 120 --unix-socket /run/rakazo-web/web.sock http://127.0.0.1/ | grep -qx 'ok 127.0.0.1'"
        )
        machine.succeed("systemctl is-active rakazo-web.service")

    with subtest("stopping the stack removes the socket, and starting it again brings it back"):
        machine.succeed("systemctl stop rakazo.target", timeout=120)
        # systemd removes the socket file as the socket unit stops, which may come just after
        # `systemctl stop` returns.
        machine.wait_until_fails("test -e /run/rakazo-web/web.sock", timeout=30)
        machine.succeed("systemctl start rakazo.target", timeout=300)
        machine.wait_for_unit("rakazo-web.service", timeout=300)
        machine.succeed("curl -fsS --unix-socket /run/rakazo-web/web.sock http://127.0.0.1/ | grep -qx 'ok 127.0.0.1'")
  '';
}
