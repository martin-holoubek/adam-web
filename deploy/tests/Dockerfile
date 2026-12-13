# Throwaway environment of deploy/tests/run.sh: bash, git and rsync, no SSH
# client; the container runs without network (--network none).
FROM debian:trixie-20261123-slim

RUN apt-get update \
	&& apt-get install -y --no-install-recommends git rsync \
	&& rm -rf /var/lib/apt/lists/*
