#!/system/bin/sh
# TetherSubnetPatch - Universal install-time DEX patcher
# Patches PrivateAddressCoordinator.requestDownstreamAddress()
# to always return 10.0.11.1/24

SKIPUNZIP=1

# ---- Config ----
FIXED_IP="10.0.11.1"
FIXED_PREFIX=24
APEX_NAME="com.android.tethering"
JAR_NAME="service-connectivity.jar"
APEX_JAR="/apex/${APEX_NAME}/javalib/${JAR_NAME}"
CLASS_PATTERN="PrivateAddressCoordinator.smali"
METHOD_SIG="requestDownstreamAddress"

ui_print "========================================="
ui_print " Tether Subnet Patch (Universal)"
ui_print " Target: ${FIXED_IP}/${FIXED_PREFIX}"
ui_print "========================================="

# ---- Extract module files ----
ui_print "- Extracting module files..."
unzip -o "$ZIPFILE" -d "$MODPATH" -x 'META-INF/*' >&2

# ---- Verify source JAR exists ----
if [ ! -f "$APEX_JAR" ]; then
  abort "! ${JAR_NAME} not found at ${APEX_JAR}"
fi

ui_print "- Source JAR: ${APEX_JAR}"

# ---- Setup work directory ----
WORK="/data/local/tmp/tsp_work"
rm -rf "$WORK"
mkdir -p "$WORK/smali_out"

BAKSMALI="$MODPATH/tools/baksmali.jar"
SMALI="$MODPATH/tools/smali.jar"
ZIPBUILDER="$MODPATH/tools/zipbuilder.jar"

# ---- Extract classes.dex from JAR ----
ui_print "- Extracting classes.dex..."
unzip -o "$APEX_JAR" classes.dex -d "$WORK" >&2
if [ ! -f "$WORK/classes.dex" ]; then
  rm -rf "$WORK"
  abort "! Failed to extract classes.dex from ${JAR_NAME}"
fi

# ---- Disassemble ----
ui_print "- Disassembling DEX (this may take a moment)..."
mkdir -p "$WORK/dalvik-cache"
if ! ANDROID_DATA="$WORK" CLASSPATH="$BAKSMALI" \
    /system/bin/app_process / \
    com.android.tools.smali.baksmali.Main disassemble \
    "$WORK/classes.dex" -o "$WORK/smali_out" 2>&1; then
  rm -rf "$WORK"
  abort "! baksmali failed"
fi

# ---- Find the target smali file ----
ui_print "- Searching for ${CLASS_PATTERN}..."
SMALI_FILE=$(find "$WORK/smali_out" -name "$CLASS_PATTERN" -type f | head -1)
if [ -z "$SMALI_FILE" ]; then
  rm -rf "$WORK"
  abort "! ${CLASS_PATTERN} not found in DEX"
fi
ui_print "  Found: ${SMALI_FILE#$WORK/smali_out/}"

# ---- Verify method exists ----
if ! grep -q "\.method public ${METHOD_SIG}" "$SMALI_FILE"; then
  rm -rf "$WORK"
  abort "! Method ${METHOD_SIG} not found in smali"
fi

# ---- Detect inner class names from the file itself ----
IPV4_PREFIX_REQ=$(grep -o 'L[^;]*PrivateAddressCoordinator\$Ipv4PrefixRequest;' "$SMALI_FILE" | head -1)
if [ -z "$IPV4_PREFIX_REQ" ]; then
  rm -rf "$WORK"
  abort "! Could not detect Ipv4PrefixRequest inner class"
fi
ui_print "  Ipv4PrefixRequest: ${IPV4_PREFIX_REQ}"

IIPV4_PREFIX_REQ=$(grep -o 'L[^;]*IIpv4PrefixRequest;' "$SMALI_FILE" | head -1)
if [ -z "$IIPV4_PREFIX_REQ" ]; then
  rm -rf "$WORK"
  abort "! Could not detect IIpv4PrefixRequest interface"
fi

SELF_CLASS=$(grep '^\.class' "$SMALI_FILE" | head -1 | awk '{print $NF}')
ui_print "  Class: ${SELF_CLASS}"

# ---- Build replacement method ----
ui_print "- Patching ${METHOD_SIG}..."

# Split IP into hex bytes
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

    # Build InetAddress for ${FIXED_IP}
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

    # Build LinkAddress(InetAddress, prefixLength=${FIXED_PREFIX})
    new-instance v2, Landroid/net/LinkAddress;
    const/16 v3, ${HEX_PREFIX}
    invoke-direct {v2, v1, v3}, Landroid/net/LinkAddress;-><init>(Ljava/net/InetAddress;I)V

    # Register in mDownstreams
    iget-object p0, p0, ${SELF_CLASS}->mDownstreams:Landroid/util/ArrayMap;
    invoke-virtual {p0, v0, v2}, Landroid/util/ArrayMap;->put(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;

    return-object v2
.end method
PATCH_EOF

# ---- Apply patch: replace entire method block ----
# Use file-based awk approach (Android toybox awk can't handle multiline -v)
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

if [ ! -s "$PATCHED_SMALI" ]; then
  rm -rf "$WORK"
  abort "! Patch produced empty output"
fi

# Verify patch was applied
if ! grep -q "Patched: always return fixed address" "$PATCHED_SMALI"; then
  rm -rf "$WORK"
  abort "! Patch verification failed"
fi

cp "$PATCHED_SMALI" "$SMALI_FILE"

# ---- Reassemble ----
ui_print "- Reassembling DEX..."
if ! ANDROID_DATA="$WORK" CLASSPATH="$SMALI" \
    /system/bin/app_process / \
    com.android.tools.smali.smali.Main assemble \
    "$WORK/smali_out" -o "$WORK/classes_patched.dex" 2>&1; then
  rm -rf "$WORK"
  abort "! smali assembly failed"
fi

if [ ! -s "$WORK/classes_patched.dex" ]; then
  rm -rf "$WORK"
  abort "! Assembled DEX is empty"
fi

# ---- Build patched JAR ----
# Use ZipBuilder DEX tool: copies all entries from original JAR,
# replacing classes.dex with the patched one — no zip binary needed.
ui_print "- Building patched JAR..."
if ! ANDROID_DATA="$WORK" CLASSPATH="$ZIPBUILDER" \
    /system/bin/app_process / ZipBuilder \
    "$APEX_JAR" classes.dex "$WORK/classes_patched.dex" "$WORK/${JAR_NAME}" 2>&1; then
  rm -rf "$WORK"
  abort "! ZipBuilder failed"
fi
if [ ! -s "$WORK/${JAR_NAME}" ]; then
  rm -rf "$WORK"
  abort "! Patched JAR is empty"
fi

# ---- Install patched JAR into module data ----
ui_print "- Installing patched JAR..."
JARDIR="$MODPATH/jar"
mkdir -p "$JARDIR"
cp "$WORK/${JAR_NAME}" "$JARDIR/${JAR_NAME}"

# ---- Save metadata for OTA detection ----
mkdir -p "$MODPATH/config"
md5sum "$APEX_JAR" | cut -d' ' -f1 > "$MODPATH/config/jar_md5"
echo "$APEX_JAR" > "$MODPATH/config/jar_path"

# ---- Cleanup ----
rm -rf "$WORK"

# ---- Set permissions ----
set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/tools/baksmali.jar" 0 0 0644
set_perm "$MODPATH/tools/smali.jar" 0 0 0644
set_perm "$MODPATH/tools/zipbuilder.jar" 0 0 0644
set_perm "$MODPATH/jar/${JAR_NAME}" 0 0 0644

ui_print ""
ui_print "- Patch complete!"
ui_print "- ${FIXED_IP}/${FIXED_PREFIX} will be used for USB tethering"
ui_print "- Reboot to activate"
ui_print "========================================="
