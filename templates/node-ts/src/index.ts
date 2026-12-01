import { createServer, type IncomingMessage, type ServerResponse } from "node:http";

const rawPort = process.env.PORT?.trim();
const port = rawPort ? Number(rawPort) : 3000;
if (!Number.isInteger(port) || port < 1 || port > 65535) {
  console.error(`invalid PORT ${JSON.stringify(rawPort)}: must be an integer 1..65535`);
  process.exit(1);
}

function writeJson(res: ServerResponse, status: number, body: unknown): void {
  res.writeHead(status, {
    "content-type": "application/json",
    "x-content-type-options": "nosniff",
  });
  res.end(JSON.stringify(body));
}

const server = createServer((req: IncomingMessage, res: ServerResponse) => {
  const path = (req.url ?? "/").split("?")[0];
  if (req.method === "GET" && path === "/") {
    writeJson(res, 200, { ok: true, stack: "node-ts", time: new Date().toISOString() });
    return;
  }
  if (req.method === "GET" && path === "/healthz") {
    writeJson(res, 200, { ok: true });
    return;
  }
  writeJson(res, 404, { ok: false, error: "not found" });
});

// Explicit HTTP timeouts: slow/malicious clients must not hold sockets indefinitely.
server.headersTimeout = 5_000;
server.requestTimeout = 10_000;
server.keepAliveTimeout = 60_000;

server.on("error", (err) => {
  console.error("server error:", err);
  process.exit(1);
});

server.listen(port, "0.0.0.0", () => {
  console.log(`kit-sample-ts listening on :${port}`);
});

function shutdown(signal: string): void {
  console.log(`received ${signal}, shutting down gracefully...`);
  const failsafe = setTimeout(() => {
    console.error("shutdown timed out, forcing exit");
    process.exit(1);
  }, 10_000);
  failsafe.unref();

  server.close((err) => {
    clearTimeout(failsafe);
    if (err) {
      console.error("close error:", err);
      process.exit(1);
    }
    process.exit(0);
  });
}

process.on("SIGTERM", () => shutdown("SIGTERM"));
process.on("SIGINT", () => shutdown("SIGINT"));
