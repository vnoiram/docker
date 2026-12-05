# Static file server for the directory mounted at /srv.
#   docker run --rm -p 127.0.0.1:8080:8080 -v "$PWD":/srv:ro local/http-serve
FROM alpine:3.25

RUN apk add --no-cache darkhttpd

USER nobody
EXPOSE 8080
ENTRYPOINT ["darkhttpd", "/srv", "--port", "8080"]
