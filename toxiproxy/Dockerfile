# Toxiproxy (network fault injection) with the CLI and a shell available.
#   docker run -d --name toxi -p 127.0.0.1:8474:8474 -p 127.0.0.1:9000:9000 local/toxiproxy
#   docker exec toxi toxiproxy-cli create -l 0.0.0.0:9000 -u db:5432 db
#   docker exec toxi toxiproxy-cli toxic add -t latency -a latency=500 db
FROM ghcr.io/shopify/toxiproxy:2.13.0 AS upstream

FROM alpine:3.25

COPY --from=upstream /toxiproxy /usr/local/bin/toxiproxy-server
COPY --from=upstream /toxiproxy-cli /usr/local/bin/toxiproxy-cli
COPY toxiproxy.json /config/toxiproxy.json

USER nobody
EXPOSE 8474
ENTRYPOINT ["toxiproxy-server", "-host=0.0.0.0", "-config=/config/toxiproxy.json"]
