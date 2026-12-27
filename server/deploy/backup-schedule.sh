#!/usr/bin/env bash
# Runs backup.sh once a day in Compose's `backup` service (docs/DEPLOY.md
# §4), as install.sh's systemd timer does on a host without Docker.
#
#   BACKUP_TIME      when, HH:MM in the container's clock, UTC (03:30)
#   RETENTION_DAYS   how long a backup is kept, read by backup.sh itself
#
# At start it takes a backup at once if the last day has none: the first
# start shows straight away that backups work, and a host that was off at
# BACKUP_TIME catches up. A backup that fails is said in the log and turns
# the container `unhealthy` (FAILED, which its healthcheck looks for) until
# one succeeds.
#
# It starts as root only to hand /backups to the image's own user: Docker
# creates a missing bind mount as root's, where backup.sh, run as that user,
# could not write. Everything after that runs as that user.
set -euo pipefail

BACKUP_DIR="${BACKUP_DIR:-/backups}"
BACKUP_TIME="${BACKUP_TIME:-03:30}"
FAILED=/tmp/backup-failed

if [ "$(id -u)" -eq 0 ]; then
    chown sparagne:sparagne "$BACKUP_DIR"
    exec setpriv --reuid sparagne --regid sparagne --init-groups bash "$0"
fi

if ! [[ "$BACKUP_TIME" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]]; then
    echo "backup-schedule.sh: SPARAGNE_BACKUP_TIME is $BACKUP_TIME, not HH:MM" >&2
    exit 1
fi

run_backup() {
    if backup.sh; then
        rm -f "$FAILED"
    else
        touch "$FAILED"
        echo "backup-schedule.sh: the backup failed" >&2
    fi
}

# server.sqlite is the second file backup.sh writes.
recent="$(find "$BACKUP_DIR" -mindepth 2 -maxdepth 2 -name server.sqlite -mmin -1440 -print -quit)"
if [ -z "$recent" ]; then
    run_backup
fi

while true; do
    now="$(date +%s)"
    next="$(date -d "today $BACKUP_TIME" +%s)"
    if [ "$next" -le "$now" ]; then
        next="$(date -d "tomorrow $BACKUP_TIME" +%s)"
    fi
    echo "backup-schedule.sh: next backup at $(date -d "@$next" '+%F %H:%M %Z')"
    sleep "$((next - now))"
    run_backup
done
