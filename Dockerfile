# syntax=docker/dockerfile:1
# The Wired Classic server (default target "wired") and its tracker (target "trackerd"), see docs/docker.md

FROM debian:trixie-slim AS build
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
		cmake gcc libc6-dev libedit-dev libncurses-dev libsqlite3-dev libssl-dev libunistring-dev libxml2-dev \
		ninja-build zlib1g-dev \
	&& rm -rf /var/lib/apt/lists/*
COPY . /source
RUN cmake -G Ninja -S /source -B /build -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTING=OFF \
		-DCMAKE_EXE_LINKER_FLAGS=-Wl,--as-needed \
		-DWIRED_ROOT=/data -DTRACKERD_ROOT=/data \
		-DWD_USER=wired -DWD_GROUP=wired -DWT_USER=wired -DWT_GROUP=wired \
	&& cmake --build /build --target wired trackerd

FROM debian:trixie-slim AS base
# openssl is used to create the admin password and by the health check
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
		libsqlite3-0 libunistring5 libxml2 openssl \
	&& rm -rf /var/lib/apt/lists/* \
	&& groupadd --gid 1000 wired \
	&& useradd --uid 1000 --gid wired --no-create-home --home-dir /data --shell /usr/sbin/nologin wired \
	&& install -d -o wired -g wired -m 750 /data
COPY --chmod=755 docker/healthcheck.sh /usr/local/bin/healthcheck
COPY --chmod=755 docker/set-legacy-tls.sh /usr/local/bin/set-legacy-tls
WORKDIR /data
USER wired
ARG VERSION
LABEL org.opencontainers.image.source=https://github.com/docmeth02/wired \
	org.opencontainers.image.licenses=BSD-2-Clause \
	org.opencontainers.image.version=$VERSION
COPY libwired/LICENSE /usr/local/share/doc/libwired/

FROM base AS trackerd
LABEL org.opencontainers.image.title="Wired Classic tracker"
COPY trackerd/LICENSE /usr/local/share/doc/trackerd/
COPY --from=build /build/trackerd/trackerd /usr/local/bin/
COPY --from=build /build/trackerd/etc/trackerd.conf /source/trackerd/run/banlist /source/trackerd/run/categories /usr/local/share/trackerd/
COPY --chmod=755 docker/trackerd.sh /usr/local/bin/start-trackerd
EXPOSE 2002/tcp 2002/udp
# every check writes three lines to the log, so they are rare once the tracker is up
HEALTHCHECK --interval=5m --timeout=15s --start-period=1m --start-interval=5s --retries=2 \
	CMD ["healthcheck", "/data/etc/trackerd.conf"]
ENTRYPOINT ["start-trackerd"]

FROM base AS wired
LABEL org.opencontainers.image.title="Wired Classic server"
COPY wired/LICENSE /usr/local/share/doc/wired/
COPY --from=build /build/wired/wired /usr/local/bin/
COPY --from=build /build/wired/etc/wired.conf /source/wired/run/banlist /source/wired/run/groups /source/wired/run/news /source/wired/run/users /usr/local/share/wired/
COPY --from=build /source/wired/run/files /usr/local/share/wired/files
COPY --chmod=755 docker/wired.sh /usr/local/bin/start-wired
EXPOSE 2000 2001
# every check writes three lines to the log, so they are rare once the server is up
HEALTHCHECK --interval=5m --timeout=15s --start-period=1m --start-interval=5s --retries=2 \
	CMD ["healthcheck", "/data/etc/wired.conf"]
ENTRYPOINT ["start-wired"]
