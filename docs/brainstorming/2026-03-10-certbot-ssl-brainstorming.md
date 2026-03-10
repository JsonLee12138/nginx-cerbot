# Certbot SSL Brainstorming

- Date: 2026-03-10
- Role: general strategist
- Topic: Deploy Certbot locally with Docker Compose to obtain and renew Let's Encrypt SSL certificates for public domains

## Problem Statement And Goals

The goal is to deploy Certbot in the local deployment stack so it can apply for and renew Let's Encrypt certificates for public domains served through an existing Docker Compose based Nginx gateway.

Target scope:
- Support single-domain certificates such as `api.example.com`
- Support multi-domain certificates such as `api.example.com` and `www.example.com`
- Do not support wildcard certificates in this phase
- Keep the existing Nginx based ingress model
- Favor a design that is easy to debug and safe to operate

## Constraints And Assumptions

- The repository currently has no existing deployment implementation to extend, so this design is greenfield.
- The runtime model is Docker Compose.
- Nginx already exists or is planned as the public ingress container.
- Nginx has an existing Docker network for upstream application communication.
- Public DNS records for the target domains can point to the current server.
- Ports 80 and 443 can be exposed publicly.
- The current phase excludes wildcard certificates, so DNS-01 is not required.
- The user wants Certbot specifically, not a replacement ingress that manages certificates automatically.

## Candidate Approaches

### Approach 1: Docker Compose `Nginx + Certbot` with shared `webroot` and certificate volumes

Summary:
- Keep Nginx as the only public entrypoint.
- Add a Certbot container.
- Use HTTP-01 validation through a shared challenge directory.
- Store certificates in a shared persistent volume mounted by both containers.

Advantages:
- Matches the current Docker Compose and Nginx setup.
- Keeps responsibilities clear: Nginx serves traffic, Certbot manages certificates.
- Easy to inspect challenge files and certificate outputs.
- Minimal architectural change.

Trade-offs:
- Requires precise Nginx routing for `/.well-known/acme-challenge/`.
- Requires a reload step after renewal.

### Approach 2: Host-based Certbot with containerized Nginx

Summary:
- Run Certbot on the host as a scheduled task.
- Keep Nginx in Docker.
- Share certificate directories between host and container.

Advantages:
- Traditional and familiar Certbot operating model.
- Simple renewal scheduling with host cron or systemd timer.

Trade-offs:
- Splits operational logic between host and Compose.
- Increases environment coupling.
- Less clean than a fully containerized setup for this project.

### Approach 3: Replace the ingress layer with Traefik or Caddy

Summary:
- Move away from Certbot and use an ingress that manages ACME automatically.

Advantages:
- Reduces long-term certificate operations.
- Automatic TLS is simpler once migration is complete.

Trade-offs:
- Does not meet the current request to deploy Certbot.
- Requires ingress migration and more change than necessary.

## Recommended Design

Choose Approach 1.

Reasoning:
- It fits the current constraints directly.
- It preserves the existing Nginx and Docker Compose model.
- It avoids the awkward boundary between host automation and containerized ingress.
- It is the most predictable option for first deployment and later troubleshooting.

## Architecture

- Nginx remains the only container that exposes ports 80 and 443.
- Certbot runs as a separate service in the same Docker Compose stack.
- Nginx and Certbot share two persistent paths:
  - ACME challenge webroot
  - Let's Encrypt certificate storage
- The Docker network remains relevant for Nginx to reach backend services, but certificate issuance depends on public HTTP reachability and shared storage, not just inter-container networking.
- Initial certificate issuance should happen before the final HTTPS-only routing rules are enforced.

## Components

### Nginx

Responsibilities:
- Listen on ports 80 and 443
- Serve the ACME challenge path from the shared webroot
- Load certificates from the shared Let's Encrypt volume
- Proxy HTTPS traffic to upstream application containers

### Certbot

Responsibilities:
- Perform the initial certificate request
- Renew certificates on schedule
- Write challenge files into the shared webroot
- Write certificates and renewal metadata into the shared certificate volume

### Shared Webroot

Purpose:
- Supports HTTP-01 validation
- Read by Nginx
- Written by Certbot

### Shared Let's Encrypt Volume

Purpose:
- Stores `live`, `archive`, and `renewal` data
- Must be persistent and backed up

## Data Flow

### Initial Issuance

1. DNS points the public domain to the current server.
2. Let's Encrypt validation servers request `http://domain/.well-known/acme-challenge/<token>`.
3. Nginx serves the token file from the shared webroot.
4. Certbot proves domain control and receives the certificate.
5. Certbot stores the certificate and key in the shared certificate volume.
6. Nginx reloads and begins serving HTTPS with the new certificate.

### Normal HTTPS Traffic

1. Clients connect to Nginx over HTTPS.
2. Nginx reads the certificate and private key from the shared volume.
3. Nginx terminates TLS.
4. Nginx proxies traffic to application services on the internal Docker network.

### Renewal

1. A scheduled Certbot run triggers `renew`.
2. Certbot performs the same HTTP-01 challenge flow when required.
3. Updated certificate files are written to the persistent volume.
4. Nginx reloads so new connections use the renewed certificate.

## Error Handling And Risks

### DNS Misconfiguration

Risk:
- Domain validation fails because traffic does not reach the target server.

Mitigation:
- Verify DNS before first issuance and before diagnosing Certbot itself.

### Port 80 Not Reachable

Risk:
- HTTP-01 validation fails.

Mitigation:
- Confirm cloud firewall, security group, host firewall, and Compose port mapping.

### Nginx Challenge Routing Conflict

Risk:
- Challenge requests are redirected or forwarded to the application and return `404`, `301`, or `302`.

Mitigation:
- Reserve a dedicated and explicit Nginx location for `/.well-known/acme-challenge/`.

### Premature HTTPS Enforcement

Risk:
- The stack attempts to enforce HTTPS before a valid certificate exists.

Mitigation:
- Use a staged rollout:
  - First make HTTP validation work
  - Then issue the certificate
  - Then enable final HTTPS behavior

### Certificate Permission Problems

Risk:
- Nginx cannot read the private key.

Mitigation:
- Keep mount paths and container file permissions consistent.

### Renewal Without Reload

Risk:
- Disk contains the new certificate, but Nginx continues serving the old one.

Mitigation:
- Include a deterministic reload action in the renewal workflow.

### Let's Encrypt Rate Limits

Risk:
- Repeated failed attempts block additional immediate requests in the production environment.

Mitigation:
- Validate the full flow against the staging environment first.

### Persistent Volume Loss

Risk:
- Certificate material and renewal metadata are lost.

Mitigation:
- Treat the Let's Encrypt volume as critical persistent data and back it up.

## Validation And Test Strategy

### Preflight Checks

- Confirm DNS A or AAAA records point to the correct server.
- Confirm ports 80 and 443 are publicly reachable.
- Confirm Nginx can serve a test file from the ACME challenge location.

### First End-To-End Validation

- Use Let's Encrypt staging first.
- Verify successful HTTP-01 validation.
- Verify certificate files are written to persistent storage.
- Verify Nginx can reload and serve HTTPS correctly.

### Production Validation

- Confirm `http://domain` behaves as intended.
- Confirm `https://domain` serves the expected application.
- Confirm the served certificate subject, chain, and expiration date are correct.

### Renewal Validation

- Run a renewal dry-run.
- Verify challenge routing still works.
- Verify the reload action runs successfully.
- Verify operational logs make success and failure states obvious.

### Rollback Strategy

- If HTTPS is misconfigured, revert to the last known-good Nginx configuration and keep HTTP reachable.
- If production issuance fails, stop retrying blindly and return to staging-based diagnosis.

## Operational Decisions

- Wildcard certificate support is intentionally deferred.
- Certbot should not be responsible for rewriting Nginx configuration automatically.
- Certificates should never be baked into images.
- Certificate storage should be isolated from application data.

## Open Questions

- Which exact domains will be included in the first certificate request?
- What mechanism should trigger Nginx reload after renewal in the final implementation?
- What backup policy should protect the Let's Encrypt persistent volume?

## Final Recommendation

Implement a Docker Compose design where:
- Nginx remains the public ingress
- Certbot runs as a dedicated companion service
- HTTP-01 validation uses a shared webroot
- Certificates live in a shared persistent volume
- Renewal includes an explicit Nginx reload step

This design is the best fit for the stated constraints because it keeps the existing ingress model, satisfies the requirement to use Certbot, and minimizes operational ambiguity during issuance and renewal.
