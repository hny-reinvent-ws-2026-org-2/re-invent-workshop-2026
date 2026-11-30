// Plain TCP forwarder: the deployment URL -> the web NodePort in k3s.
// TCP (not HTTP) so websockets, SSE and everything else pass through untouched.
// While nothing listens on the target (the demo is not deployed yet, or the pods are starting) a client gets an HTTP 503, so the deployment is
// healthy before the first demo deploy and a browser sees a clear message.
import net from "node:net";

const listenPort = Number(process.env.PORT);
const target = { host: "127.0.0.1", port: Number(process.env.TARGET_PORT ?? 30080) };
const body = "The demo is not running on this Box yet.\n";
const unavailable =
  `HTTP/1.1 503 Service Unavailable\r\nContent-Type: text/plain\r\nContent-Length: ${body.length}\r\nConnection: close\r\n\r\n${body}`;

net
  .createServer((client) => {
    const upstream = net.connect(target);
    let connected = false;
    const close = () => {
      client.destroy();
      upstream.destroy();
    };
    upstream.on("connect", () => {
      connected = true;
      client.pipe(upstream).pipe(client);
    });
    client.on("error", close);
    upstream.on("error", () => {
      if (connected) return close();
      client.end(unavailable);
      upstream.destroy();
    });
    upstream.on("close", () => client.destroy());
  })
  .listen(listenPort, "0.0.0.0", () =>
    console.log(`forwarding :${listenPort} -> ${target.host}:${target.port}`),
  );
