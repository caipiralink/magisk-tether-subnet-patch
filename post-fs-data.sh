#!/system/bin/sh
# TetherSubnetPatch - Bind mount patched JAR over APEX original
# Runs in post-fs-data mode (before zygote starts)

MODDIR=${0%/*}
JAR_NAME="service-connectivity.jar"
APEX_JAR="/apex/com.android.tethering/javalib/${JAR_NAME}"
PATCHED_JAR="${MODDIR}/jar/${JAR_NAME}"
LOGFILE="/data/local/tmp/tsp_mount.log"

log() {
  echo "$(date '+%H:%M:%S') $1" >> "$LOGFILE"
}

log "=== post-fs-data start ==="

if [ ! -f "$PATCHED_JAR" ]; then
  log "ERROR: patched JAR not found at ${PATCHED_JAR}"
  exit 1
fi

if [ ! -f "$APEX_JAR" ]; then
  log "ERROR: APEX JAR not found at ${APEX_JAR}"
  exit 1
fi

# Bind mount patched JAR over the APEX original
mount --bind "$PATCHED_JAR" "$APEX_JAR"
if [ $? -eq 0 ]; then
  log "Bind mount OK: ${PATCHED_JAR} -> ${APEX_JAR}"
else
  log "ERROR: bind mount failed"
fi

log "=== post-fs-data end ==="
