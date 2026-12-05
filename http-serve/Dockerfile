# Static file server (with directory listing) for the directory mounted at /srv.
#   docker run --rm -p 127.0.0.1:8080:8080 -v "$PWD":/srv:ro local/http-serve
# Dotfiles and dot-directories (.env, .git/, ...) are never served.
FROM docker.io/library/caddy:2.11-alpine

COPY Caddyfile /etc/caddy/Caddyfile

RUN chown -R nobody:nobody /data /config
USER nobody
EXPOSE 8080
