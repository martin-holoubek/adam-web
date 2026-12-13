// Port forwarding inside the site-check container (docker/bin/site-check).
//
// FORWARDS="8080=web:80 8180=host.docker.internal:8180" listens on each port
// at 127.0.0.1 and forwards the connections to the given address. With
// --add-host <name>.localhost:127.0.0.1 (Chromium maps *.localhost to the
// loopback by itself), the checks request the pages by the site's own host
// name and port, like a browser on the computer: the Host header passes the
// trusted host patterns and the absolute URLs of the site (canonical,
// hreflang, sitemap) are the ones it really serves.
import net from 'node:net';
import { writeFileSync } from 'node:fs';

const rules = (process.env.FORWARDS || '').split(/\s+/).filter(Boolean).map((rule) => {
  const match = rule.match(/^(\d+)=([A-Za-z0-9._-]+):(\d+)$/);
  if (!match) {
    console.error(`invalid forwarding rule: ${rule}`);
    process.exit(2);
  }
  return { port: Number(match[1]), host: match[2], target: Number(match[3]) };
});

await Promise.all(rules.map(({ port, host, target }) => new Promise((resolve, reject) => {
  const server = net.createServer((client) => {
    const upstream = net.connect(target, host);
    client.pipe(upstream).pipe(client);
    client.on('error', () => upstream.destroy());
    upstream.on('error', () => client.destroy());
  });
  server.on('error', reject);
  server.listen(port, '127.0.0.1', resolve);
})));
writeFileSync('/tmp/site-check-forward.ready', '');
