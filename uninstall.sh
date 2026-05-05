#!/system/bin/sh
# TetherSubnetPatch - Cleanup on uninstall
# Magisk removes module files automatically; this handles extra cleanup

LOGFILE="/data/local/tmp/tsp_service.log"
MOUNT_LOG="/data/local/tmp/tsp_mount.log"

# Remove log files
rm -f "$LOGFILE" "$MOUNT_LOG"

# Remove any leftover work directory
rm -rf /data/local/tmp/tsp_work
