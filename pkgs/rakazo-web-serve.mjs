// Serves Rakazo's web UI on a unix socket. Run as `node rakazo-web-serve.mjs <apps/web>`.
//
// The socket is the one systemd passes in (socket activation: LISTEN_FDS, with LISTEN_PID naming
// this process), or else WEB_SOCKET, a path this process binds itself. The web server is the
// one upstream builds (dist-server/index.js): importing it defines createWebServer and does not
// listen, since it listens only when run as the entry point.
import { lstatSync, unlinkSync } from "node:fs";
import net from "node:net";
import path from "node:path";
import { pathToFileURL } from "node:url";

const [webRoot] = process.argv.slice(2);
if (!webRoot) throw new Error("usage: rakazo-web-serve <apps/web directory>");

const { createWebServer } = await import(
  pathToFileURL(path.join(webRoot, "dist-server", "index.js")).href
);
const server = createWebServer(webRoot, process.env);

// A unix socket has no peer address. In TCP mode the proxy in front of the web server is on
// 127.0.0.1, so a request over this socket is given that address too: the upstream's forwarded-for
// and client-IP logic then see the same hop, and the client's address is kept.
server.on("connection", (socket) => {
  if (!socket.remoteAddress) Object.defineProperty(socket, "remoteAddress", { value: "127.0.0.1" });
});

// systemd hands its first socket on as fd 3 (SD_LISTEN_FDS_START).
const SD_LISTEN_FDS_START = 3;
const passed =
  process.env.LISTEN_PID === String(process.pid) && Number(process.env.LISTEN_FDS) >= 1;

// Whether some process is accepting connections on the socket at this path.
const isServed = (socketPath) =>
  new Promise((resolve) => {
    const probe = net.connect(socketPath);
    probe.once("connect", () => {
      probe.destroy();
      resolve(true);
    });
    probe.once("error", () => resolve(false));
  });

if (passed) {
  server.listen({ fd: SD_LISTEN_FDS_START }, () =>
    process.stdout.write(`Web listening on the socket systemd passed in\n`),
  );
} else {
  const socket = process.env.WEB_SOCKET?.trim();
  if (!socket) {
    throw new Error("no listening socket: run under systemd socket activation, or set WEB_SOCKET");
  }
  const existing = lstatSync(socket, { throwIfNoEntry: false });
  if (existing) {
    // A socket that nothing accepts on was left by a killed run, and is replaced. A live one
    // belongs to another server, and a regular file is not ours to remove.
    if (!existing.isSocket()) throw new Error(`${socket} exists and is not a socket`);
    if (await isServed(socket)) throw new Error(`${socket} is already served by another process`);
    unlinkSync(socket);
  }
  server.listen(socket, () => process.stdout.write(`Web listening on ${socket}\n`));
}

for (const signal of ["SIGTERM", "SIGINT"]) {
  process.once(signal, () => {
    server.close(() => process.exit(0));
    server.closeAllConnections();
    // A WebSocket upgrade keeps its socket open past closeAllConnections; do not wait on it forever.
    setTimeout(() => process.exit(0), 10_000).unref();
  });
}
