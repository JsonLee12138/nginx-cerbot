# Encrypt

Docker Compose stack for obtaining and renewing Let's Encrypt SSL certificates using Certbot with an Nginx reverse proxy.

## Features

- **Multi-domain support** — configure all domains in a single `domains.conf` file
- **Automated renewal** — Certbot checks for renewal every 12 hours inside its container
- **Automatic reload** — Nginx reloads every 6 hours to pick up renewed certificates
- **Staged rollout** — HTTP-only bootstrap, then certificate issuance, then HTTPS
- **Independent per-domain configs** — each domain gets its own Nginx config file; one failure doesn't block others

## Prerequisites

- Docker and Docker Compose v2
- A server with ports 80 and 443 publicly reachable
- DNS A/AAAA records pointing your domains to the server

## Project Structure

```
encrypt/
├── docker-compose.yml          # Nginx + Certbot services
├── domains.conf                # Domain-to-upstream mapping
├── nginx/
│   ├── nginx.conf              # Main Nginx config
│   ├── conf.d/                 # Generated per-domain configs (do not edit manually)
│   └── templates/
│       ├── http.conf.template  # HTTP-only template (bootstrap phase)
│       └── ssl.conf.template   # Full HTTP+HTTPS template
└── scripts/
    └── init-ssl.sh             # First-time certificate issuance
```

## Quick Start

### 1. Configure Domains

Edit `domains.conf` with your domains and their upstream services:

```
api.example.com    app:3000
www.example.com    web:8080
admin.example.com  admin:4000
```

Each line maps a public domain to a Docker service and port on the `gateway` network.

### 2. Connect Your Application

Your upstream services must join the `gateway` network. In your application's `docker-compose.yml`:

```yaml
services:
  app:
    image: your-app
    networks:
      - gateway

networks:
  gateway:
    external: true
```

### 3. Test with Staging

Always validate with Let's Encrypt staging first to avoid rate limits:

```bash
./scripts/init-ssl.sh you@example.com --staging
```

Verify that:
- HTTP responds on port 80
- Certificates are issued (browser will show untrusted — that's expected for staging)
- HTTPS proxies to your upstream correctly

### 4. Issue Production Certificates

Once staging works, run without the `--staging` flag:

```bash
./scripts/init-ssl.sh you@example.com
```

### 5. Done

The stack is now running. Certbot renews certificates automatically. No cron jobs or host-level setup needed.

## How It Works

### Initial Certificate Issuance (`init-ssl.sh`)

The script performs a staged rollout for each domain:

1. Generates HTTP-only Nginx config (serves ACME challenge files)
2. Starts Nginx on port 80
3. Runs `certbot certonly --webroot` to prove domain ownership via HTTP-01
4. Generates full SSL Nginx config (HTTPS termination + reverse proxy)
5. Reloads Nginx and starts the complete stack

### Automated Renewal

After initialization, both containers run continuous loops:

| Container | Loop | Purpose |
|-----------|------|---------|
| Certbot | `certbot renew` every 12h | Renews certificates nearing expiration |
| Nginx | `nginx -s reload` every 6h | Loads renewed certificates into memory |

No host-level cron or systemd timer is required.

## Adding a New Domain

1. Add the domain to `domains.conf`:
   ```
   new.example.com  new-service:8080
   ```

2. Point DNS to your server

3. Re-run the init script:
   ```bash
   ./scripts/init-ssl.sh you@example.com
   ```

Existing certificates are preserved — Certbot skips domains that already have valid certificates.

## Troubleshooting

### Certificate issuance fails

- **DNS**: verify `dig +short your-domain.com` returns your server's IP
- **Firewall**: confirm ports 80 and 443 are open (cloud security group, host firewall, etc.)
- **Nginx logs**: `docker compose logs nginx`
- **Certbot logs**: check output from `init-ssl.sh` or `docker compose logs certbot`

### HTTPS not working after renewal

Nginx reloads every 6 hours. To force an immediate reload:

```bash
docker compose exec nginx nginx -s reload
```

### Rate limits

Let's Encrypt enforces [rate limits](https://letsencrypt.org/docs/rate-limits/) on production. Always test with `--staging` first. If you hit a limit, wait before retrying.

### Check certificate details

```bash
echo | openssl s_client -connect your-domain.com:443 -servername your-domain.com 2>/dev/null | openssl x509 -noout -dates -subject
```

## Volumes

| Volume | Purpose | Backup? |
|--------|---------|---------|
| `certbot-webroot` | ACME challenge files (ephemeral) | No |
| `certbot-certs` | Certificates, keys, renewal metadata | **Yes** |

Back up the `certbot-certs` volume to avoid re-issuance after data loss.

## Limitations

- **No wildcard certificates** — only specific domain names via HTTP-01 validation
- **Single server** — not designed for multi-node or load-balanced setups
- **No automatic Nginx config generation** — `init-ssl.sh` must be re-run when adding domains

## License

MIT
