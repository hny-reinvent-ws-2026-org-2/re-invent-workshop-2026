// Plain TCP forwarder: the deployment URL -> the web NodePort in k3s.
// TCP (not HTTP) so websockets, SSE and everything else pass through untouched.
import net from "node:net";

const listenPort = Number(process.env.PORT);
const target = { host: "127.0.0.1", port: Number(process.env.TARGET_PORT ?? 30080) };

net
  .createServer((client) => {
    const upstream = net.connect(target);
    client.pipe(upstream).pipe(client);
    const close = () => {
      client.destroy();
      upstream.destroy();
    };
    client.on("error", close);
    upstream.on("error", close);
  })
  .listen(listenPort, "0.0.0.0", () =>
    console.log(`forwarding :${listenPort} -> ${target.host}:${target.port}`),
  );
