# Echo server: replies with the received request as JSON.
# Handy for testing reverse proxies, headers and load balancers.
FROM python:3.13-alpine

COPY echo.py /app/echo.py
USER nobody
ENV PORT=8080
EXPOSE 8080
ENTRYPOINT ["python", "-u", "/app/echo.py"]
