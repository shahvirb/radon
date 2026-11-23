#!/usr/bin/env bash
# Rebuild my-hermes and recreate the hermes container.
#
# Usage: ./update.sh [--force] [--no-pull] [--foreground] [--build-only]
#   --force       recreate even if the built image matches the running one
#   --build-only  build and report whether a recreate is needed; don't recreate
#   --no-pull     don't refresh base images (nousresearch/hermes-agent, op)
#   --foreground  recreate inline instead of detaching (only when NOT running
#                 from inside the hermes container / an ssh session it owns)
#
# Why detached by default: when Hermes runs this over SSH, the recreate kills
# the SSH client's container, the session gets SIGHUP, and compose can die
# between "remove old" and "start new". The recreate step re-execs this script
# under nohup+setsid so it survives; its output goes to $LOG.
#
# Rollback (printed on failure too):
#   docker tag my-hermes:rollback my-hermes:latest
#   docker compose up -d --no-build --force-recreate --no-deps hermes

set -euo pipefail

SERVICE=hermes
CONTAINER=hermes
ROLLBACK_TAG=my-hermes:rollback
HEALTH_URL=http://localhost:8642/health
# First start after an upgrade can run config migrations and rebuild the
# dependency environment before the API listens; 60s was observed too short.
HEALTH_TIMEOUT=180
LOG="${HOME}/hermes-redeploy.log"
LOCK="${XDG_RUNTIME_DIR:-/tmp}/hermes-update.lock"

cd "$(dirname "$(readlink -f "$0")")"

log() { printf '[%s] %s\n' "$(date '+%F %T')" "$*"; }
die() { log "ERROR: $*" >&2; exit 1; }

print_rollback() {
    cat <<EOF
Rollback:
  cd $PWD
  docker tag $ROLLBACK_TAG $IMAGE
  docker compose up -d --no-build --force-recreate --no-deps $SERVICE
EOF
}

running_image_id() { docker inspect -f '{{.Image}}' "$CONTAINER" 2>/dev/null || true; }

# ---- recreate + health check (runs detached unless --foreground) -----------
recreate() {
    log "Recreating $SERVICE with $IMAGE"
    if ! docker compose up -d --no-build --force-recreate --no-deps "$SERVICE"; then
        log "ERROR: docker compose up failed"
        print_rollback
        exit 1
    fi

    log "Waiting up to ${HEALTH_TIMEOUT}s for $HEALTH_URL"
    local deadline=$((SECONDS + HEALTH_TIMEOUT))
    while (( SECONDS < deadline )); do
        if curl -fsS -o /dev/null --max-time 3 "$HEALTH_URL"; then
            log "Healthy. Running image: $(running_image_id)"
            exit 0
        fi
        sleep 2
    done

    log "ERROR: health check failed after ${HEALTH_TIMEOUT}s"
    docker logs --tail 100 "$CONTAINER" 2>&1 || true
    print_rollback
    exit 1
}

# Internal mode: the detached child. Lock fd 9 is inherited from the parent.
if [[ "${1:-}" == "--_recreate" ]]; then
    IMAGE="$2"
    sleep 3   # let the caller's session receive the parent's output first
    recreate
fi

# ---- args --------------------------------------------------------------------
FORCE=0 PULL=1 FOREGROUND=0 BUILD_ONLY=0
for arg in "$@"; do
    case "$arg" in
        --force) FORCE=1 ;;
        --no-pull) PULL=0 ;;
        --foreground) FOREGROUND=1 ;;
        --build-only) BUILD_ONLY=1 ;;
        -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
        *) die "unknown argument: $arg" ;;
    esac
done

# ---- preflight ---------------------------------------------------------------
exec 9>"$LOCK"
flock -n 9 || die "another update is running (lock: $LOCK)"

[[ -L .env && "$(readlink .env)" == "../.env" ]] || die ".env must be a symlink to ../.env"
[[ -f hermes.env ]] || die "hermes.env missing; render it with op-unpack.sh"
docker compose config -q || die "compose config invalid"
IMAGE="$(docker compose config --images "$SERVICE")"
[[ -n "$IMAGE" ]] || die "could not resolve image name for $SERVICE"

# ---- rollback point ------------------------------------------------------------
OLD_ID="$(running_image_id)"
# The running container's image can be pruned out from under it once its tag
# moves; fall back to the pre-build tag so there's still a known-good target.
if [[ -n "$OLD_ID" ]] && docker image inspect "$OLD_ID" >/dev/null 2>&1; then
    docker tag "$OLD_ID" "$ROLLBACK_TAG"
    log "Tagged running image ${OLD_ID:7:12} as $ROLLBACK_TAG"
elif docker image inspect "$IMAGE" >/dev/null 2>&1; then
    docker tag "$IMAGE" "$ROLLBACK_TAG"
    log "WARNING: running image ${OLD_ID:7:12} no longer exists locally;" \
        "$ROLLBACK_TAG -> pre-build $IMAGE instead"
else
    log "WARNING: no rollback image available (no running image, no existing $IMAGE)"
fi

# ---- build ---------------------------------------------------------------------
build_args=()
(( PULL )) && build_args+=(--pull)
log "Building $SERVICE ${build_args[*]:-}"
docker compose build "${build_args[@]}" "$SERVICE" || die "build failed; running container untouched"

NEW_ID="$(docker image inspect -f '{{.Id}}' "$IMAGE")"
log "Built $IMAGE -> ${NEW_ID:7:12}"

# ---- skip if unchanged ---------------------------------------------------------
if [[ "$NEW_ID" == "$OLD_ID" && $FORCE -eq 0 ]]; then
    log "Already current; nothing to recreate (use --force to recreate anyway)"
    exit 0
fi

if (( BUILD_ONLY )); then
    log "Build only: running ${OLD_ID:7:12}, built ${NEW_ID:7:12}; rerun without --build-only to recreate"
    exit 0
fi

# ---- recreate --------------------------------------------------------------------
if (( FOREGROUND )); then
    recreate
fi

log "Recreating detached; follow with: tail -f $LOG"
nohup setsid "$0" --_recreate "$IMAGE" </dev/null >"$LOG" 2>&1 &
