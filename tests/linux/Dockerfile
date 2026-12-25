# The tools for building and testing on Linux, see scripts/test-linux.sh
FROM debian:trixie-slim
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
		cmake gcc git iproute2 libc6-dev libedit-dev libncurses-dev libsqlite3-dev libssl-dev libunistring-dev libxml2-dev \
		ncurses-term ninja-build openssl procps python3 tzdata zlib1g-dev \
	&& rm -rf /var/lib/apt/lists/*
RUN useradd --create-home tester && install -d -o tester /build
