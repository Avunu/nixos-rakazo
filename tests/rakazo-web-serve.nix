# Runs pkgs/rakazo-web-serve.mjs the ways the web unit can run it, against a stand-in for the web
# bundle (tests/support/web-serve.py): on the socket systemd passes in, on a WEB_SOCKET path it
# binds itself, and refusing to start without either.
{
  runCommand,
  python3,
  nodejs,
}:
runCommand "rakazo-web-serve-test" { nativeBuildInputs = [ python3 ]; } ''
  export NODE=${nodejs}/bin/node SERVE=${../pkgs/rakazo-web-serve.mjs} WEBROOT=$PWD/web
  python3 ${./support/web-serve.py}
  touch $out
''
