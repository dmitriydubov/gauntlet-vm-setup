#!/usr/bin/env bash
# Preload and smoke-test Testcontainers images inside agy-gauntlet VM
set -euo pipefail

IMAGES=(
  "postgres:16.10-alpine"
  "rabbitmq:4.1.2-alpine"
  "testcontainers/ryuk:0.14.0"
  "chainguard/minio@sha256:ad134b2dd572ae0d989d6807c3e45516cc75a34883a8021db2ff04be5d1d496a"
)

echo "==> [1/4] Pulling Testcontainers images directly from registries"
for img in "${IMAGES[@]}"; do
  echo "--- docker pull $img ---"
  docker pull "$img"
done

echo "==> [2/4] Verifying Docker CgroupDriver=systemd and real docker pause / unpause"
CGROUP_DRIVER="$(docker info --format '{{.CgroupDriver}}')"
echo "CgroupDriver: ${CGROUP_DRIVER}"
[ "$CGROUP_DRIVER" = "systemd" ]

PAUSE_CID="$(docker run -d --rm postgres:16.10-alpine sleep 30)"
trap 'docker rm -f "$PAUSE_CID" >/dev/null 2>&1 || true' EXIT
docker pause "$PAUSE_CID"
STATE_PAUSED="$(docker inspect -f '{{.State.Paused}}' "$PAUSE_CID")"
echo "Container paused state: ${STATE_PAUSED}"
[ "$STATE_PAUSED" = "true" ]
docker unpause "$PAUSE_CID"
STATE_UNPAUSED="$(docker inspect -f '{{.State.Paused}}' "$PAUSE_CID")"
echo "Container unpaused state: ${STATE_UNPAUSED}"
[ "$STATE_UNPAUSED" = "false" ]
docker rm -f "$PAUSE_CID" >/dev/null 2>&1 || true
trap - EXIT

echo "==> [3/4] Verifying RabbitMQ 4.1.2-alpine & Erlang monotonic clock on ARM64 vz"
docker run --rm rabbitmq:4.1.2-alpine erl -noshell -eval \
  'T1 = erlang:monotonic_time(), timer:sleep(20), T2 = erlang:monotonic_time(), io:format("erlang_monotonic_ok delta=~p~n", [T2 - T1]), halt(0).'

RMQ_CID="$(docker run -d --rm rabbitmq:4.1.2-alpine)"
trap 'docker rm -f "$RMQ_CID" >/dev/null 2>&1 || true' EXIT
for i in $(seq 1 30); do
  if docker exec "$RMQ_CID" rabbitmqctl await_startup --timeout 5 >/dev/null 2>&1; then
    echo "RabbitMQ broker startup: OK (attempt ${i})"
    break
  fi
  if [ "$i" -eq 30 ]; then
    echo "ERROR: RabbitMQ failed to start within timeout" >&2
    docker logs "$RMQ_CID" >&2 || true
    exit 1
  fi
  sleep 1
done
docker rm -f "$RMQ_CID" >/dev/null 2>&1 || true
trap - EXIT

echo "==> [4/4] Cached Docker images:"
docker images --digests
