#!/usr/bin/env bash
set -euo pipefail

# -------------------------------------------------------------------
# init-ssl.sh — First-time certificate issuance for all domains
#
# Usage:
#   ./scripts/init-ssl.sh <email> [--staging]
#
# Reads domains from domains.conf and for each domain:
#   1. Generates HTTP-only Nginx config (ACME challenge)
#   2. Starts Nginx
#   3. Issues certificate via Certbot
#   4. Generates full SSL Nginx config
#   5. Reloads Nginx
#
# After all domains are done, starts the full stack (including
# the Certbot renewal loop).
# -------------------------------------------------------------------

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
CONF_DIR="$PROJECT_DIR/nginx/conf.d"
TEMPLATES_DIR="$PROJECT_DIR/nginx/templates"
DOMAINS_FILE="$PROJECT_DIR/domains.conf"

if [ $# -lt 1 ]; then
    echo "Usage: $0 <email> [--staging]"
    echo ""
    echo "  email      Email for Let's Encrypt notifications"
    echo "  --staging  Use Let's Encrypt staging environment (recommended for first test)"
    exit 1
fi

EMAIL="$1"
STAGING_FLAG=""

if [ "${2:-}" = "--staging" ]; then
    STAGING_FLAG="--staging"
    echo ">>> Using Let's Encrypt STAGING environment"
fi

if [ ! -f "$DOMAINS_FILE" ]; then
    echo "ERROR: $DOMAINS_FILE not found"
    exit 1
fi

# Parse domains.conf — skip comments and blank lines
DOMAINS=()
UPSTREAMS=()
while IFS= read -r line || [ -n "$line" ]; do
    line="$(echo "$line" | sed 's/#.*//' | xargs)"
    [ -z "$line" ] && continue
    domain="$(echo "$line" | awk '{print $1}')"
    upstream="$(echo "$line" | awk '{print $2}')"
    if [ -z "$domain" ] || [ -z "$upstream" ]; then
        echo "WARNING: Skipping malformed line: $line"
        continue
    fi
    DOMAINS+=("$domain")
    UPSTREAMS+=("$upstream")
done < "$DOMAINS_FILE"

if [ ${#DOMAINS[@]} -eq 0 ]; then
    echo "ERROR: No domains found in $DOMAINS_FILE"
    exit 1
fi

echo ">>> Found ${#DOMAINS[@]} domain(s):"
for i in "${!DOMAINS[@]}"; do
    echo "    ${DOMAINS[$i]} -> ${UPSTREAMS[$i]}"
done
echo ""

# Step 1: Generate HTTP-only configs for all domains
echo ">>> Step 1: Deploying HTTP-only Nginx configs"
rm -f "$CONF_DIR"/*.conf
for i in "${!DOMAINS[@]}"; do
    domain="${DOMAINS[$i]}"
    sed "s/DOMAIN_PLACEHOLDER/$domain/g" "$TEMPLATES_DIR/http.conf.template" \
        > "$CONF_DIR/$domain.conf"
    echo "    Created $domain.conf (HTTP-only)"
done

# Step 2: Start Nginx
echo ">>> Step 2: Starting Nginx"
docker compose -f "$PROJECT_DIR/docker-compose.yml" up -d nginx
sleep 2

if ! docker compose -f "$PROJECT_DIR/docker-compose.yml" ps nginx | grep -q "Up\|running"; then
    echo "ERROR: Nginx failed to start. Check logs:"
    docker compose -f "$PROJECT_DIR/docker-compose.yml" logs nginx
    exit 1
fi
echo "    Nginx is running"

# Step 3: Issue certificates for each domain
echo ">>> Step 3: Requesting certificates"
FAILED=()
for i in "${!DOMAINS[@]}"; do
    domain="${DOMAINS[$i]}"
    echo ""
    echo "    [$((i+1))/${#DOMAINS[@]}] Requesting certificate for $domain"
    if docker compose -f "$PROJECT_DIR/docker-compose.yml" run --rm certbot certonly \
        --webroot \
        --webroot-path=/var/www/certbot \
        --email "$EMAIL" \
        --agree-tos \
        --no-eff-email \
        --domain "$domain" \
        $STAGING_FLAG; then
        echo "    OK: $domain"
    else
        echo "    FAILED: $domain"
        FAILED+=("$domain")
    fi
done

# Step 4: Generate SSL configs for successful domains, keep HTTP-only for failed ones
echo ""
echo ">>> Step 4: Deploying final Nginx configs"
for i in "${!DOMAINS[@]}"; do
    domain="${DOMAINS[$i]}"
    upstream="${UPSTREAMS[$i]}"

    # Check if this domain failed
    is_failed=false
    for f in "${FAILED[@]+"${FAILED[@]}"}"; do
        [ "$f" = "$domain" ] && is_failed=true && break
    done

    if [ "$is_failed" = true ]; then
        echo "    $domain — kept HTTP-only (certificate failed)"
        continue
    fi

    sed -e "s/DOMAIN_PLACEHOLDER/$domain/g" \
        -e "s|UPSTREAM_PLACEHOLDER|$upstream|g" \
        "$TEMPLATES_DIR/ssl.conf.template" \
        > "$CONF_DIR/$domain.conf"
    echo "    $domain — SSL enabled -> $upstream"
done

# Step 5: Reload Nginx and start full stack
echo ">>> Step 5: Starting full stack"
docker compose -f "$PROJECT_DIR/docker-compose.yml" up -d
docker compose -f "$PROJECT_DIR/docker-compose.yml" exec nginx nginx -s reload

# Summary
echo ""
echo "=== Done ==="
for i in "${!DOMAINS[@]}"; do
    domain="${DOMAINS[$i]}"
    upstream="${UPSTREAMS[$i]}"

    is_failed=false
    for f in "${FAILED[@]+"${FAILED[@]}"}"; do
        [ "$f" = "$domain" ] && is_failed=true && break
    done

    if [ "$is_failed" = true ]; then
        echo "  [FAIL] $domain — certificate not issued"
    else
        echo "  [ OK ] https://$domain -> $upstream"
    fi
done

if [ -n "$STAGING_FLAG" ]; then
    echo ""
    echo "  NOTE: You used --staging. Certificates are NOT trusted by browsers."
    echo "  Re-run without --staging for production certificates:"
    echo "    $0 $EMAIL"
fi

if [ ${#FAILED[@]} -gt 0 ]; then
    echo ""
    echo "  Some domains failed. Check that:"
    echo "    - DNS A/AAAA records point to this server"
    echo "    - Port 80 is publicly reachable"
    echo "    - No firewall blocks HTTP traffic"
    exit 1
fi
