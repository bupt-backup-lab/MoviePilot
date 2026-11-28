FROM --platform=linux/arm64 alpine:3.21

ARG BUNDLE_ARCHIVE=dist/moviepilot-v3-alpine-aarch64.tar.gz

ENV LANG=C.UTF-8 \
    TZ=Asia/Shanghai \
    CONFIG_DIR=/config \
    PORT=3001 \
    NGINX_PORT=3000

RUN apk add --no-cache bash curl gcompat ca-certificates tzdata

WORKDIR /opt/moviepilot
COPY ${BUNDLE_ARCHIVE} /tmp/moviepilot-bundle.tar.gz
RUN tar -xzf /tmp/moviepilot-bundle.tar.gz -C /opt/moviepilot \
    && rm -f /tmp/moviepilot-bundle.tar.gz \
    && mkdir -p /config

EXPOSE 3000 3001
VOLUME ["/config"]

ENTRYPOINT ["/opt/moviepilot/start.sh", "--foreground"]
