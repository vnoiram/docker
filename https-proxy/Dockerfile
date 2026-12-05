# HTTPS reverse proxy with a local CA (Caddy `tls internal`).
#   docker run -d --name https-proxy -p 127.0.0.1:8443:8443 \
#     -e UPSTREAM=http://host.containers.internal:3000 local/https-proxy
# Trust the generated root CA:
#   docker cp https-proxy:/data/caddy/pki/authorities/local/root.crt .
FROM docker.io/library/caddy:2.11-alpine

COPY Caddyfile /etc/caddy/Caddyfile

# Run unprivileged; certificates and the CA live in /data (mount a volume
# there to keep the same CA across restarts).
RUN chown -R nobody:nobody /data /config
USER nobody

ENV SITE_ADDRESS=localhost \
    UPSTREAM=http://host.containers.internal:8080
EXPOSE 8080 8443
