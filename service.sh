#!/system/bin/sh
# TetherSubnetPatch - OTA detection and auto-repatch
# Runs in late_start service mode (after boot completes)

MODDIR=${0%/*}
JAR_NAME="service-connectivity.jar"
APEX_JAR="/apex/com.android.tethering/javalib/${JAR_NAME}"
SAVED_MD5_FILE="${MODDIR}/config/jar_md5"
LOGFILE="/data/local/tmp/tsp_service.log"

BAKSMALI="${MODDIR}/tools/baksmali.jar"
SMALI="${MODDIR}/tools/smali.jar"
ZIPBUILDER="${MODDIR}/tools/zipbuilder.jar"

FIXED_IP="10.0.11.1"
FIXED_PREFIX=24
CLASS_PATTERN="PrivateAddressCoordinator.smali"
METHOD_SIG="requestDownstreamAddress"

log() {
  echo "$(date '+%H:%M:%S') $1" >> "$LOGFILE"
}

log "=== service.sh start ==="

# ---- Check if OTA changed the JAR ----
if [ ! -f "$SAVED_MD5_FILE" ]; then
  log "No saved checksum found, skipping OTA check"
  exit 0
fi

SAVED_MD5=$(cat "$SAVED_MD5_FILE")

# Unmount to read the real APEX JAR underneath
umount "$APEX_JAR" 2>/dev/null
CURRENT_MD5=$(md5sum "$APEX_JAR" | cut -d' ' -f1)

if [ "$CURRENT_MD5" = "$SAVED_MD5" ]; then
  log "JAR unchanged (${CURRENT_MD5}), re-mounting patched JAR"
  mount --bind "${MODDIR}/jar/${JAR_NAME}" "$APEX_JAR"
  log "=== service.sh end (no OTA) ==="
  exit 0
fi

log "JAR changed! OTA detected (saved=${SAVED_MD5}, current=${CURRENT_MD5})"
log "Starting auto-repatch..."

# ---- Repatch logic (same as customize.sh but headless) ----
WORK="/data/local/tmp/tsp_work"
rm -rf "$WORK"
mkdir -p "$WORK/smali_out"

# Extract classes.dex
unzip -o "$APEX_JAR" classes.dex -d "$WORK" 2>/dev/null
if [ ! -f "$WORK/classes.dex" ]; then
  log "ERROR: failed to extract classes.dex"
  mount --bind "${MODDIR}/jar/${JAR_NAME}" "$APEX_JAR"
  rm -rf "$WORK"
  exit 1
fi

# Disassemble
log "Disassembling..."
mkdir -p "$WORK/dalvik-cache"
if ! ANDROID_DATA="$WORK" CLASSPATH="$BAKSMALI" \
    /system/bin/app_process / \
    com.android.tools.smali.baksmali.Main disassemble \
    "$WORK/classes.dex" -o "$WORK/smali_out" 2>>"$LOGFILE"; then
  log "ERROR: baksmali failed"
  mount --bind "${MODDIR}/jar/${JAR_NAME}" "$APEX_JAR"
  rm -rf "$WORK"
  exit 1
fi

# Find smali file
SMALI_FILE=$(find "$WORK/smali_out" -name "$CLASS_PATTERN" -type f | head -1)
if [ -z "$SMALI_FILE" ]; then
  log "ERROR: ${CLASS_PATTERN} not found"
  mount --bind "${MODDIR}/jar/${JAR_NAME}" "$APEX_JAR"
  rm -rf "$WORK"
  exit 1
fi
log "Found: ${SMALI_FILE}"

# Detect class references
IPV4_PREFIX_REQ=$(grep -o 'L[^;]*PrivateAddressCoordinator\$Ipv4PrefixRequest;' "$SMALI_FILE" | head -1)
IIPV4_PREFIX_REQ=$(grep -o 'L[^;]*IIpv4PrefixRequest;' "$SMALI_FILE" | head -1)
SELF_CLASS=$(grep '^\.class' "$SMALI_FILE" | head -1 | awk '{print $NF}')

if [ -z "$IPV4_PREFIX_REQ" ] || [ -z "$IIPV4_PREFIX_REQ" ] || [ -z "$SELF_CLASS" ]; then
  log "ERROR: could not detect class references"
  mount --bind "${MODDIR}/jar/${JAR_NAME}" "$APEX_JAR"
  rm -rf "$WORK"
  exit 1
fi

# Build hex bytes
IFS='.' read -r B1 B2 B3 B4 <<EOF
${FIXED_IP}
EOF
HEX_B1=$(printf "0x%x" "$B1")
HEX_B2=$(printf "0x%x" "$B2")
HEX_B3=$(printf "0x%x" "$B3")
HEX_B4=$(printf "0x%x" "$B4")
HEX_PREFIX=$(printf "0x%x" "$FIXED_PREFIX")

# Generate patched method
cat > "$WORK/patch_method.smali" << PATCH_EOF
.method public ${METHOD_SIG}(${IIPV4_PREFIX_REQ})Landroid/net/LinkAddress;
    # Patched: always return fixed address ${FIXED_IP}/${FIXED_PREFIX}
    .locals 4

    new-instance v0, ${IPV4_PREFIX_REQ}
    invoke-direct {v0, p1}, ${IPV4_PREFIX_REQ}-><init>(${IIPV4_PREFIX_REQ})V

    const/4 v1, 0x4
    new-array v1, v1, [B
    const/4 v3, 0x0
    const/16 v2, ${HEX_B1}
    aput-byte v2, v1, v3
    const/4 v3, 0x1
    const/16 v2, ${HEX_B2}
    aput-byte v2, v1, v3
    const/4 v3, 0x2
    const/16 v2, ${HEX_B3}
    aput-byte v2, v1, v3
    const/4 v3, 0x3
    const/16 v2, ${HEX_B4}
    aput-byte v2, v1, v3
    invoke-static {v1}, Ljava/net/InetAddress;->getByAddress([B)Ljava/net/InetAddress;
    move-result-object v1
    check-cast v1, Ljava/net/Inet4Address;

    new-instance v2, Landroid/net/LinkAddress;
    const/16 v3, ${HEX_PREFIX}
    invoke-direct {v2, v1, v3}, Landroid/net/LinkAddress;-><init>(Ljava/net/InetAddress;I)V

    iget-object p0, p0, ${SELF_CLASS}->mDownstreams:Landroid/util/ArrayMap;
    invoke-virtual {p0, v0, v2}, Landroid/util/ArrayMap;->put(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;

    return-object v2
.end method
PATCH_EOF

# Apply patch with awk (file-based, Android toybox awk can't handle multiline -v)
PATCHED_SMALI="$WORK/patched.smali"

awk '
  FILENAME == ARGV[1] {
    patch_lines[NR] = $0
    patch_count = NR
    next
  }
  /^\.method public requestDownstreamAddress\(/ { skip=1; next }
  skip && /^\.end method/ {
    skip=0
    for (i=1; i<=patch_count; i++) print patch_lines[i]
    next
  }
  !skip { print }
' "$WORK/patch_method.smali" "$SMALI_FILE" > "$PATCHED_SMALI"

if [ ! -s "$PATCHED_SMALI" ] || ! grep -q "Patched: always return fixed address" "$PATCHED_SMALI"; then
  log "ERROR: patch failed"
  mount --bind "${MODDIR}/jar/${JAR_NAME}" "$APEX_JAR"
  rm -rf "$WORK"
  exit 1
fi
cp "$PATCHED_SMALI" "$SMALI_FILE"

# Reassemble
log "Reassembling..."
if ! ANDROID_DATA="$WORK" CLASSPATH="$SMALI" \
    /system/bin/app_process / \
    com.android.tools.smali.smali.Main assemble \
    "$WORK/smali_out" -o "$WORK/classes_patched.dex" 2>>"$LOGFILE"; then
  log "ERROR: smali assembly failed"
  mount --bind "${MODDIR}/jar/${JAR_NAME}" "$APEX_JAR"
  rm -rf "$WORK"
  exit 1
fi

# Build patched JAR via ZipBuilder DEX tool (no zip binary needed)
log "Building patched JAR..."
if ! ANDROID_DATA="$WORK" CLASSPATH="$ZIPBUILDER" \
    /system/bin/app_process / ZipBuilder \
    "$APEX_JAR" classes.dex "$WORK/classes_patched.dex" "$WORK/${JAR_NAME}" >> "$LOGFILE" 2>&1; then
  log "ERROR: ZipBuilder failed"
  mount --bind "${MODDIR}/jar/${JAR_NAME}" "$APEX_JAR"
  rm -rf "$WORK"
  exit 1
fi
if [ ! -s "$WORK/${JAR_NAME}" ]; then
  log "ERROR: patched JAR is empty"
  mount --bind "${MODDIR}/jar/${JAR_NAME}" "$APEX_JAR"
  rm -rf "$WORK"
  exit 1
fi

# Replace module's patched JAR
cp "$WORK/${JAR_NAME}" "${MODDIR}/jar/${JAR_NAME}"
chmod 0644 "${MODDIR}/jar/${JAR_NAME}"

# Update saved checksum
echo "$CURRENT_MD5" > "$SAVED_MD5_FILE"

# Cleanup
rm -rf "$WORK"

log "Repatch complete! Rebooting to apply..."

# Reboot to activate new patched JAR
setprop sys.powerctl reboot
