#!/bin/sh
# Load an image tarball, start it, and wait for Docker to call it healthy.
# This runs on the host because the health status belongs to Docker: the
# pipeline engine does not evaluate HEALTHCHECK.
#
# usage: healthcheck.sh <image.tar> <amd64|arm64>
set -eu

tarball=$1
expected=$2

image=$(docker load -q -i "$tarball" | sed -n 's/^Loaded image ID: //p;s/^Loaded image: //p' | head -1)
[ -n "$image" ] || { echo "docker load reported no image" >&2; exit 1; }

arch=$(docker image inspect -f '{{.Architecture}}' "$image")
[ "$arch" = "$expected" ] || { echo "image is $arch, expected $expected" >&2; exit 1; }

container=$(docker run -d -p 127.0.0.1:5335:5335 "$image")
trap 'docker logs "$container"; docker rm -f "$container" >/dev/null' EXIT

# The first probe can be a whole interval (30s) after the start.
tries=45
while [ "$tries" -gt 0 ]; do
  status=$(docker inspect -f '{{.State.Health.Status}}' "$container")
  echo "health: $status"
  case "$status" in
    healthy)
      curl -fsS http://127.0.0.1:5335/health
      echo
      exit 0
      ;;
    unhealthy) exit 1 ;;
  esac
  tries=$((tries - 1))
  sleep 2
done
echo "container did not become healthy in 90s" >&2
exit 1
