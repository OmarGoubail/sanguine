# syntax=docker/dockerfile:1.7
# Reproducible build of sanguine-server for Linux x86-64.
# Inputs are pinned by digest or SHA-256: base image, Blood toolchain, Clang package, server/package.lock.
# Build context is the repository root. Only server/ is copied into the build.

ARG DEBIAN=debian:trixie-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979

FROM ${DEBIAN} AS build
ARG CLANG_VERSION=1:19.1.7-3+b1
RUN apt-get update \
 && apt-get install -y --no-install-recommends "clang-19=${CLANG_VERSION}" ca-certificates libc6-dev git \
 && ln -s /usr/bin/clang-19 /usr/local/bin/clang \
 && rm -rf /var/lib/apt/lists/*
ADD --checksum=sha256:22bc7b4896607dfc0d69dab91db54416b94367b81646e77d12054f682866ec9a \
    https://github.com/anomalyco/blood/releases/download/v0.0.23/blood-0.0.23-linux-x86_64.tar.gz /tmp/blood.tgz
RUN mkdir /opt/blood && tar xzf /tmp/blood.tgz -C /opt/blood && rm /tmp/blood.tgz
ENV PATH=/opt/blood:$PATH HOME=/root
WORKDIR /src/server
COPY server/ /src/server/
RUN rm -rf .blood build \
 && blood pkg fetch \
 && blood build sanguine_server.main -o /out/sanguine-server \
 && sha256sum /out/sanguine-server

# TLS front end: the pinned Caddy binary without its cap_net_bind_service file capability,
# so it runs with every capability dropped. It listens on 18443 only.
FROM caddy@sha256:4c6e91c6ed0e2fa03efd5b44747b625fec79bc9cd06ac5235a779726618e530d AS front
RUN cp /usr/bin/caddy /usr/bin/caddy.nocap && mv /usr/bin/caddy.nocap /usr/bin/caddy
USER 10001:10001

FROM ${DEBIAN}
RUN groupadd --system --gid 10001 sanguine \
 && useradd --system --uid 10001 --gid 10001 --home-dir /nonexistent --shell /usr/sbin/nologin sanguine \
 && mkdir -p /data /backups /run/sanguine \
 && chown 10001:10001 /data /backups
COPY --from=build --chown=0:0 --chmod=0755 /out/sanguine-server /usr/local/bin/sanguine-server
USER 10001:10001
ENV SANGUINE_ADDR=127.0.0.1 SANGUINE_PORT=8080
ENTRYPOINT ["/usr/local/bin/sanguine-server"]
CMD ["serve"]
