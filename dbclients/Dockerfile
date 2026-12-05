# Database / cache clients: psql, mariadb, redis-cli (valkey), sqlite3.
FROM alpine:3.25

RUN apk add --no-cache \
      bash postgresql-client mariadb-client valkey-cli sqlite \
 && ln -s /usr/bin/valkey-cli /usr/local/bin/redis-cli

CMD ["bash"]
