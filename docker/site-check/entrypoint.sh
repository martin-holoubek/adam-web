#!/bin/sh
# Entry point of the site-check image: starts the port forwarding of the local
# sites (forward.mjs, FORWARDS environment variable), then runs the command.
set -eu
rm -f /tmp/site-check-forward.ready
node /opt/site-check/forward.mjs &
tries=0
until [ -f /tmp/site-check-forward.ready ]; do
	tries=$((tries + 1))
	if [ "$tries" -gt 100 ] || ! kill -0 "$!" 2>/dev/null; then
		echo "The port forwarding did not start (FORWARDS=${FORWARDS:-})." >&2
		exit 2
	fi
	sleep 0.1
done
exec "$@"
