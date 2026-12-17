#!/bin/bash
# Runs Liberator 0.3.0's Golden Gate steps by hand on a PC whose only graphics is an Intel HD 5500 (8086:1616).
# Updated for kit 3.0.0-beta.12. NO fake GPU ID any more: the kit has a built-in "test" graphics path for AMD and
# Intel iGPUs. Golden Gate detects the HD 5500 itself and the kit's driver_test package (NMXGPU + GPU firmware) is
# installed by the "finish" step. This is a BETA: the kit says it has not been started on this kind of PC yet
# (and HD 5500 is a laptop chip, which it lists as untried too), so it may not reach the desktop.
#
# What beta.12 changes for this script (checked against beta.9 on 2026-12-16):
#  - install-igpu.sh now has the loader-path / entitlement fix built in (it places the loader through aux_place, which keeps
#    the kext-collection-management entitlement), so the fixkit patch is no longer needed. fixkit stays in this script
#    only as a harmless check: it finds nothing to patch in beta.12 and does nothing.
#  - install-igpu.sh also clears the download "quarantine" flag on everything it places, and fetches GPU firmware from
#    NullMoth's mirror first (SHA-256 checked), upstream only as the fallback. igpu-apply still needs internet.
#  - driver_test (NMXGPU, NMXAccel, firmware list) is STILL byte-identical to beta.4/9/11: same MD5s in its MANIFEST. So
#    the HD 5500 eDP / scan-out problems are NOT fixed by the driver; expect the same result as before on that.
#  - new packages driver_arcxe (Intel Arc A-series, DG2) and driver_rdna4 (Radeon RX 9000, Navi 48) are for those cards.
#    They do not cover the HD 5500 (Broadwell); Golden Gate keeps using driver_test for it. v3-kit.json adds arcxefb=1 as an
#    Arc-only boot argument; the HD 5500 does not get it.
#  - Liberator's v3-kit.pin must be the one that matches this kit. If "prep" says the checksum does not match the pin,
#    use the Liberator build that ships the pin for this kit (set DEVKIT to its Contents/Resources); this script does not skip it.
# Your macOS Tahoe is not touched; the way back is "cancel" below, or the OpenCore picker -> macOS Tahoe ->
# Liberator -> Cancel Golden Gate.
#
# Run from macOS Tahoe, one step at a time:
#   bash golden-gate-litemint11.sh prep         back up EFI, check the kit's checksum, put it in place (root-owned)
#   bash golden-gate-litemint11.sh preflight    checks only, changes nothing. Look for "graphics path: test"
#   bash golden-gate-litemint11.sh stage        copies EFI/OC to EFI/OC-27-staged; the firmware still starts EFI/OC
#   bash golden-gate-litemint11.sh collections  builds the macOS 27 kernel collections
#   bash golden-gate-litemint11.sh installer    downloads ~26 GB from Apple, lays macOS 27 on new volumes
#   bash golden-gate-litemint11.sh finish       installs the kit's system package and the Intel iGPU driver
#   bash golden-gate-litemint11.sh activate     makes macOS 27 the DEFAULT startup entry (the risky one)
#   bash golden-gate-litemint11.sh cancel       puts the old startup files back and removes what stage made
#
#   bash golden-gate-litemint11.sh mount         mounts your EFI partition, then the macOS 27 volumes (you choose each)
#   bash golden-gate-litemint11.sh bootargs      read-only: shows the boot-args in your OpenCore configs and whether NVRAM
#                                                "Delete" lists boot-args (without it an old boot-args in NVRAM can override
#                                                the config you edited; Reset NVRAM from the OpenCore picker clears it)
#
# Updating or re-doing ONLY the Intel GPU driver on the macOS 27 volumes (after "installer"):
#   bash golden-gate-litemint11.sh igpu-dry        checks the iGPU package against the volumes, changes nothing
#   bash golden-gate-litemint11.sh igpu-apply      installs NMXGPU + the Intel firmware (downloaded and checksummed)
#   bash golden-gate-litemint11.sh igpu-uninstall  removes exactly what igpu-apply added and puts back what it replaced
#   (igpu-* run a check that patches the old beta.9/beta.11 installer's loader lines if they are ever found; beta.12 needs none; "prep" re-unpacks a clean kit)
#
# After a start that did not reach the desktop, run this from Tahoe to gather the kit's own reports and any panic logs
# from the macOS 27 volumes into a zip on your Desktop (read-only on the volumes; look it over before sharing it):
#   bash golden-gate-litemint11.sh collect
#
# If the macOS 27 desktop comes up with no menu bar, no wallpaper and dock apps that never open, launchd may be refusing
# the kit's launch jobs because their files carry the download "quarantine" flag (launchd log: error 155). This lists the
# flagged files on the macOS 27 volumes, clears the flag, and clears it on the kit in /Library/NullMoth too:
#   bash golden-gate-litemint11.sh unquarantine
#
# Second stage, the Metal accelerator (NMXAccel + the Vulkan drivers). Do this only AFTER macOS 27 has started once
# with the plain driver. On the HD 5500 the setting that reached the desktop with Metal "Supported" was nmxintel=2 with
# NO nmxfb_pipe (the accelerator then serves apps only). nmxintel=3 fails here (eDP link info, scan-out buffer 102).
# nmxfb_pipe=1 belongs only with nmxintel=3, which the kit's own notes say is needed for the accelerator to drive the screen:
#   bash golden-gate-litemint11.sh igpu-accel-dry    same as igpu-dry but with --accel; changes nothing
#   bash golden-gate-litemint11.sh igpu-accel-apply  installs NMXGPU + NMXAccel + Vulkan drivers (--accel)
#                                                    (igpu-uninstall also removes everything this adds)
#
# Settings (override by putting them before the command):
#   DEVKIT=/path/to/Liberator.app/Contents/Resources   where nullmoth-golden-gate.sh and v3-kit.pin are
#   EFI=/Volumes/EFI                                   where your OpenCore EFI partition is mounted
#   TARBALL=/path/to/nullmoth-v3-kit-3.0.0-beta.12.tar.gz
#   SYS="/Volumes/<name>"  DATA="/Volumes/<name> - Data"   the macOS 27 volumes (the igpu steps ask if not set)
#   ACCEL=1   igpu-dry/igpu-apply: also add the Metal accelerator (igpu-accel-* set this for you). Leave OFF for the first start;
#             it is a later step. Use nmxfb_pipe=1 only together with nmxintel=3 (see the accelerator note above).
#USAGE_END
set -eu

DEVKIT="${DEVKIT:-$HOME/Downloads/Liberator.app/Contents/Resources}"
EFI="${EFI:-/Volumes/EFI}"
KITROOT=/Library/NullMoth
KIT="$KITROOT/v3-kit"           # the tarball unpacks into v3-kit/; v3-kit.json sits directly inside it
GG="$DEVKIT/nullmoth-golden-gate.sh"
PIN="$DEVKIT/v3-kit.pin"
TARBALL="${TARBALL:-$HOME/Downloads/nullmoth-v3-kit-3.0.0-beta.12.tar.gz}"
MARK="$KITROOT/.kit-sha256"
WANT_BUILD=26B123               # the macOS 27 build the kit's installers are made for
ACCEL="${ACCEL:-0}"

[ -f "$GG" ] || { echo "Cannot find $GG. Set DEVKIT to Liberator.app/Contents/Resources of the 0.3.0 app."; exit 1; }

# Mount point of a disk identifier (empty if not mounted)
mount_point() { diskutil info "$1" 2>/dev/null | sed -n 's/^ *Mount Point: *//p' | head -n 1; }

# Offer to mount an EFI partition (the one that holds your OpenCore) and set EFI to where it is mounted.
efi_menu() {
  local ids=() n=0 id sz disk dname mp a
  while read -r id sz; do
    ids+=("$id")
  done < <(diskutil list 2>/dev/null | awk '$2=="EFI"{print $NF "  " $(NF-2) " " $(NF-1)}')
  if [ "${#ids[@]}" = 0 ]; then echo "No EFI partitions found (diskutil list)."; return 1; fi
  echo "EFI partitions:"; echo
  for id in "${ids[@]}"; do
    id=${id%% *}; n=$((n + 1))
    disk=${id%s*}
    dname=$(diskutil info "$disk" 2>/dev/null | sed -n 's/^ *Device \/ Media Name: *//p' | head -n 1)
    mp=$(mount_point "$id"); [ -n "$mp" ] && mp="mounted at $mp" || mp="not mounted"
    printf '  %2d) %-10s on %-8s %-30s %s\n' "$n" "$id" "$disk" "${dname:-?}" "$mp"
  done
  echo
  echo "Pick the EFI on the disk you boot OpenCore from (not your USB stick)."
  while :; do
    read -r -p "EFI partition number (Enter to cancel): " a
    [ -n "$a" ] || return 1
    case "$a" in ''|*[!0-9]*) echo "  numbers only";; *)
      if [ "$a" -ge 1 ] && [ "$a" -le "$n" ]; then break; fi; echo "  not in the list";; esac
  done
  id=${ids[$((a - 1))]}; id=${id%% *}
  mp=$(mount_point "$id")
  if [ -z "$mp" ]; then
    sudo diskutil mount "$id" || { echo "Could not mount $id."; return 1; }
    mp=$(mount_point "$id")
  fi
  [ -n "$mp" ] || { echo "Mounted, but cannot read its mount point."; return 1; }
  EFI="$mp"; echo "EFI is at $EFI"
}

need_efi() {
  if [ -f "$EFI/EFI/OC/config.plist" ]; then mark_1401; return 0; fi
  echo "No OpenCore at $EFI/EFI/OC. Your EFI partition is probably not mounted."
  read -r -p "Find and mount it now? (Y/n): " a
  case "$a" in n|N) ;; *) efi_menu || true;; esac
  [ -f "$EFI/EFI/OC/config.plist" ] || {
    echo "Still no OpenCore at $EFI/EFI/OC."
    echo "Mount it by hand:  diskutil list ; sudo diskutil mount diskXsY   (then EFI=/Volumes/<name> bash $0 ...)"
    exit 1
  }
  mark_1401
}

# Golden Gate only accepts startup files it recognises as a 1401 build; the marker file is one way it recognises them.
mark_1401() {
  [ -f "$EFI/.1401-build" ] && return 0
  sudo touch "$EFI/.1401-build" && echo "Added the marker $EFI/.1401-build" || echo "Could not create $EFI/.1401-build"
}

run() { sudo bash "$GG" "$1" --root "$EFI" --kit "$KIT" "${@:2}"; }

# The checksum Liberator 0.3.0 expects for the kit (from its v3-kit.pin)
pin_sha() { awk '$1=="sha256"{print $2}' "$PIN" 2>/dev/null; }

# Offer to mount APFS volumes that are not mounted yet (macOS 27 is often not mounted from Tahoe).
mount_menu() {
  local ids=() names=() id name n a pick
  while IFS='|' read -r id name; do
    case "$name" in Preboot|Recovery|VM|Update|xART|Hardware|iSCPreboot|"") continue;; esac
    [ "$(diskutil info "$id" 2>/dev/null | awk -F: '/Mounted:/{gsub(/ /,"",$2); print $2}')" = "Yes" ] && continue
    ids+=("$id"); names+=("$name")
  done < <(diskutil list 2>/dev/null | awk '/APFS Volume/{id=$NF; name=""; for(i=4;i<=NF-3;i++) name=name (i>4?" ":"") $i; print id "|" name}')
  if [ "${#ids[@]}" = 0 ]; then echo "No unmounted APFS volumes found."; return 0; fi
  echo "Unmounted APFS volumes:"; echo
  n=0; for id in "${ids[@]}"; do printf '  %2d) %-36s %s\n' "$((n + 1))" "${names[$n]}" "$id"; n=$((n + 1)); done
  echo
  echo "macOS 27 shows as two volumes: its system volume and one called '... - Data'. Mount both."
  read -r -p "Numbers to mount, separated by spaces (or 'all', or Enter to skip): " a
  [ -n "$a" ] || return 0
  if [ "$a" = all ]; then a=$(seq 1 "$n"); fi
  for pick in $a; do
    case "$pick" in ''|*[!0-9]*) echo "  skipping '$pick'"; continue;; esac
    [ "$pick" -ge 1 ] && [ "$pick" -le "$n" ] || { echo "  skipping $pick: not in the list"; continue; }
    id="${ids[$((pick - 1))]}"
    echo "  mounting ${names[$((pick - 1))]} ($id)"
    sudo diskutil mount "$id" || echo "  could not mount $id"
  done
  echo
}

# Fill vols[] from /Volumes and set mac27 to the number of the macOS 27 volume (empty if none).
list_vols() {
  local v b kind
  vols=(); mac27=""; nv=0
  echo "Mounted volumes (build $WANT_BUILD is the macOS 27 this kit is made for):"; echo
  for v in /Volumes/*; do
    [ -d "$v" ] || continue
    nv=$((nv + 1)); vols+=("$v")
    b=$(/usr/libexec/PlistBuddy -c 'Print :ProductBuildVersion' "$v/System/Library/CoreServices/SystemVersion.plist" 2>/dev/null || echo "-")
    kind="data/other"; [ -d "$v/System/Library" ] && kind="system, build $b"
    [ "$b" = "$WANT_BUILD" ] && { kind="$kind  <- macOS 27"; mac27=$nv; }
    printf '  %2d) %-40s %s\n' "$nv" "$(basename "$v")" "$kind"
  done
  echo
}

# Ask which volumes are macOS 27 (SYS/DATA from the settings skip the questions). Never accepts the running macOS Tahoe.
find_vols() {
  local a b
  if [ -z "${SYS:-}" ]; then
    list_vols
    if [ -z "$mac27" ]; then
      echo "No macOS 27 volume is mounted yet."
      read -r -p "Mount volumes now? (Y/n): " a
      case "$a" in n|N) ;; *) mount_menu; list_vols;; esac
    else
      read -r -p "Mount more volumes first (e.g. the '- Data' volume)? (y/N): " a
      case "$a" in y|Y) mount_menu; list_vols;; esac
    fi
    [ "$nv" -gt 0 ] || { echo "Nothing mounted under /Volumes."; exit 1; }
    while :; do
      read -r -p "macOS 27 SYSTEM volume${mac27:+ [Enter = $mac27]} (number, or full path): " a
      [ -z "$a" ] && a=$mac27
      case "$a" in
        ''|*[!0-9]*) [ -d "$a" ] && { SYS="$a"; break; };;
        *) [ "$a" -ge 1 ] && [ "$a" -le "$nv" ] && { SYS="${vols[$((a - 1))]}"; break; };;
      esac
      echo "  not in the list and not an existing folder. Try again."
    done
  fi
  [ -d "$SYS/System/Library" ] || { echo "$SYS has no System/Library: not a system volume."; exit 1; }
  # never the macOS you are running (Tahoe)
  if [ "$(cd "$SYS" && pwd -P)" = "/" ] || [ "$(stat -f %d "$SYS")" = "$(stat -f %d /)" ] || [ "$(stat -f %d "$SYS")" = "$(stat -f %d /System/Volumes/Data)" ]; then
    echo "$SYS is the macOS you are running right now (Tahoe). Refusing: pick the macOS 27 volume."; exit 1
  fi
  b=$(/usr/libexec/PlistBuddy -c 'Print :ProductBuildVersion' "$SYS/System/Library/CoreServices/SystemVersion.plist" 2>/dev/null || echo "?")
  if [ "$b" != "$WANT_BUILD" ]; then
    echo "$SYS is build $b, not $WANT_BUILD (macOS 27). Refusing."; exit 1
  fi
  if [ -z "${DATA:-}" ]; then
    if [ -d "$SYS - Data" ]; then DATA="$SYS - Data"
    else
      read -r -p "macOS 27 DATA volume (full path, e.g. \"/Volumes/<name> - Data\"): " DATA
    fi
  fi
  [ -d "$DATA" ] || { echo "Data volume $DATA not found (see: diskutil list)."; exit 1; }
  echo; echo "macOS 27 system volume: $SYS"; echo "macOS 27 data volume:   $DATA"
}

# Read-only look at the boot-args in the OpenCore configs on the mounted EFI. Sets:
#   HASPIPE=1  if any config found has nmxfb_pipe=1
#   LEVEL3=1   if any config found has nmxintel=3
# The kernel reads boot-args from NVRAM; OpenCore's NVRAM > Add only fills it when no value is there yet, unless
# NVRAM > Delete lists boot-args. A leftover value (for example nmxintel=3 from a test) then silently wins.
HASPIPE=0; LEVEL3=0
check_bootargs() {
  local f ba lvl found=0 del
  HASPIPE=0; LEVEL3=0
  for f in "$EFI/EFI/OC-27-staged/config.plist" "$EFI/EFI/OC/config.plist"; do
    [ -f "$f" ] || continue
    found=1
    ba=$(plutil -extract "NVRAM.Add.7C436110-AB2A-4BBB-A880-FE41995C9F82.boot-args" raw -o - "$f" 2>/dev/null || true)
    echo "boot-args in ${f#"$EFI"/}:"; echo "  ${ba:-<none>}"
    lvl=$(printf '%s\n' "$ba" | sed -n 's/.*nmxintel=\([0-9]*\).*/\1/p')
    case "$lvl" in
      "") echo "  ! no nmxintel= (the Intel driver is opt-in)";;
      2)  echo "  nmxintel=2: driver renders, the firmware keeps the screen (the level that reached the desktop on the HD 5500)";;
      3)  echo "  nmxintel=3: the driver tries to take the screen (failed on the HD 5500: eDP link info, scan-out buffer 102)"; LEVEL3=1;;
      *)  echo "  nmxintel=$lvl: not a level this script knows";;
    esac
    case " $ba " in *" nmxfb_pipe=1 "*) HASPIPE=1; echo "  nmxfb_pipe=1 is set";; esac
    del=$(plutil -extract "NVRAM.Delete.7C436110-AB2A-4BBB-A880-FE41995C9F82" xml1 -o - "$f" 2>/dev/null || true)   # an array: raw would print only its length
    case "$del" in
      *boot-args*) :;;
      *) echo "  ! NVRAM > Delete does not list boot-args: an older boot-args in NVRAM can override this one (Reset NVRAM in the picker clears it)";;
    esac
  done
  [ "$found" = 1 ] || echo "(No OpenCore config under $EFI, so boot-args were not checked. 'bash $0 mount' mounts the EFI.)"
  echo
}

# Files copied from the downloaded kit can carry macOS'"'"'s download "quarantine" flag. launchd refuses to start a job
# whose plist has it (error 155), so the kernel-collection loader, the ARM translator and the kit'"'"'s other jobs never
# run. Needs SYS and DATA (find_vols). Lists the flagged files first, then clears the flag on exactly those.
unquarantine() {
  local d f n list
  list=$(mktemp -t q27)
  if mount | grep -F " on $SYS (" | grep -q 'read-only'; then
    sudo /sbin/mount -uw "$SYS" || { echo "Could not make $SYS writable."; return 1; }
  fi
  echo "Scanning for quarantined files (this can take a minute)..."
  for d in "$SYS/System/Library/LaunchDaemons" "$SYS/System/Library/LaunchAgents" "$SYS/usr/libexec" "$SYS/System/DriverKit" \
           "$DATA/Library/LaunchDaemons" "$DATA/Library/LaunchAgents" "$DATA/Library/NullMoth" "$DATA/Library/Extensions" \
           "$DATA/Library/KernelCollections" "$DATA/Library/GPUBundles" "$DATA/usr/local"; do
    [ -e "$d" ] || continue
    sudo xattr -r "$d" 2>/dev/null | sed -n 's/: com\.apple\.quarantine$//p' >> "$list" || true
  done
  n=$(wc -l < "$list" | tr -d ' ')
  if [ "$n" = 0 ]; then
    echo "No quarantined files found on the macOS 27 volumes."
  else
    echo "$n quarantined file(s):"; head -n 40 "$list" | sed 's/^/  /'; [ "$n" -gt 40 ] && echo "  ... and $((n - 40)) more"
    while IFS= read -r f; do
      if [ -n "$f" ]; then sudo xattr -d com.apple.quarantine "$f" 2>/dev/null || echo "  could not clear: $f"; fi
    done < "$list"
    echo "Cleared the quarantine flag on $n file(s)."
  fi
  rm -f "$list"
  # the kit on this Mac (so a later igpu-apply / finish copies clean files)
  sudo xattr -dr com.apple.quarantine "$KITROOT" 2>/dev/null || true
}

# Kit 3.0.0-beta.9 and beta.11 bug (checked in both tarballs; FIXED in beta.12, where this does nothing): driver_test/install-igpu.sh looks for the collection loader at
# driver/payload/usr/libexec/auxkcload, but the kit ships it at driver/payload/Library/NullMoth/bringup/auxkcload; it also
# requires an Apple-labelled .plist that is not in the kit and that the script never uses (its own comment says so); and its
# codesign line re-signs the loader without --preserve-metadata=entitlements, which the kit's own driver/auxkcload-job.sh says
# the kernel needs for a loadfilesetkc request. This applies exactly those three edits to the kit copy in /Library/NullMoth,
# keeps one backup, syntax-checks the result first, and does nothing if the kit is already fine (or the lines are not found).
fixkit() {
  local f="$KIT/driver_test/install-igpu.sh" t
  [ -f "$f" ] || return 0
  if ! grep -q 'payload/usr/libexec/auxkcload"' "$f" && ! grep -q -- '&& \[ -f "\$LJOB" \]' "$f" && ! grep -q -- '--sign - --identifier' "$f"; then
    return 0
  fi
  t=$(mktemp "${TMPDIR:-/tmp}/igpufix.XXXXXX") || return 1
  sed -e 's#payload/usr/libexec/auxkcload"#payload/Library/NullMoth/bringup/auxkcload"#' \
      -e 's# && \[ -f "\$LJOB" \]##' \
      -e 's#--sign - --identifier#--sign - --preserve-metadata=entitlements --identifier#' "$f" > "$t"
  if ! /bin/bash -n "$t"; then echo "The patched installer fails a syntax check; leaving the kit as it is."; rm -f "$t"; return 1; fi
  if ! cmp -s "$f" "$t"; then
    [ -f "$f.orig" ] || sudo cp -p "$f" "$f.orig"
    sudo cp "$t" "$f"          # overwrites the contents only: owner root, mode unchanged
    echo "Patched $f for the loader path / entitlements (original kept as install-igpu.sh.orig)."
  fi
  rm -f "$t"
}

igpu() {   # $1 = --dry-run | --apply | --uninstall
  [ -f "$KIT/driver_test/install-igpu.sh" ] || { echo "The kit is not in place at $KIT. Run: bash $0 prep"; exit 1; }
  fixkit || exit 1
  find_vols
  extra=""; [ "$ACCEL" = 1 ] && [ "$1" != "--uninstall" ] && extra="--accel"
  # shellcheck disable=SC2086
  sudo /bin/bash "$KIT/driver_test/install-igpu.sh" --payload "$KIT/driver_test" --system "$SYS" --data "$DATA" $extra "$1"
}

case "${1:-}" in
  prep)
    need_efi
    BK="$HOME/EFI-backup-$(date +%Y%m%d-%H%M%S)"
    sudo cp -R "$EFI/EFI" "$BK" && echo "EFI backed up to $BK"
    [ -f "$TARBALL" ] || { echo "Cannot find $TARBALL (set TARBALL=/path/to/the/kit.tar.gz)"; exit 1; }
    want=$(pin_sha); have=$(shasum -a 256 "$TARBALL" | awk '{print $1}')
    if [ -n "$want" ] && [ "$have" != "$want" ]; then
      echo "The kit's checksum does not match Liberator's v3-kit.pin."
      echo "  tarball: $have"; echo "  pin:     $want"
      echo "Wrong or damaged download, OR your Liberator is older than this kit (its pin is for another beta)."
      echo "Nothing was changed. Use the Liberator build that matches this kit, and point DEVKIT at its Contents/Resources."; exit 1
    fi
    echo "Kit checksum matches the pin."
    # A different kit version already in place (e.g. beta.2) is replaced, not mixed with the new one.
    if [ ! -f "$KIT/v3-kit.json" ] || [ "$(cat "$MARK" 2>/dev/null || true)" != "$have" ]; then
      sudo mkdir -p "$KITROOT"
      sudo rm -rf "$KIT"
      sudo tar -xzf "$TARBALL" -C "$KITROOT"
      echo "$have" | sudo tee "$MARK" >/dev/null
    fi
    [ -f "$KIT/v3-kit.json" ] || { echo "After unpacking, $KIT/v3-kit.json is missing. Check:  tar -tzf \"$TARBALL\" | head"; exit 1; }
    # tar copies the download's quarantine flag onto every unpacked file; launchd refuses jobs that carry it
    sudo xattr -dr com.apple.quarantine "$KITROOT" 2>/dev/null || true
    # the script trusts the kit only if root owns every file and nobody else can write to it
    sudo chown -R root:wheel "$KITROOT"
    sudo chmod -R go-w "$KITROOT"
    echo "Kit is in place at $KIT. Next: preflight"
    ;;
  preflight|stage|collections|installer|finish|cancel)
    need_efi
    run "$1"
    ;;
  activate)
    need_efi
    echo "This makes macOS 27 the default startup entry. Keep your 1401 USB stick and the EFI backup."
    read -r -p "Type YES to continue: " a
    [ "$a" = YES ] || exit 1
    run activate --confirm
    ;;
  mount)          efi_menu || true; echo; mount_menu ;;
  bootargs)       need_efi; check_bootargs ;;
  igpu-dry)       igpu --dry-run ;;
  igpu-apply)     igpu --apply ;;
  igpu-uninstall) igpu --uninstall ;;
  unquarantine)
    find_vols
    unquarantine
    echo; echo "Restart into macOS 27. If the flag was the problem, the kit's jobs now start (expect the long wait for the framebuffer to end)."
    ;;
  collect)
    find_vols
    OUT="$HOME/Desktop/macos27-logs-$(date +%Y%m%d-%H%M%S)"; mkdir -p "$OUT"
    # what the kit's start-up scripts write (nvload / ws-gate / auxkcload / start reports), crash and panic reports
    for rel in private/var/log private/var/tmp/a2x-reports Library/NullMoth/report Library/NullMoth/bringup \
               Library/NullMoth/golden-gate Library/Logs/DiagnosticReports private/var/db/PanicReporter; do
      if [ -e "$DATA/$rel" ]; then
        mkdir -p "$OUT/$rel"; sudo rsync -a --exclude 'orig' "$DATA/$rel/" "$OUT/$rel/" 2>/dev/null && echo "  collected $rel" || echo "  could not read $rel"
      else
        echo "  (none) $rel"
      fi
    done
    { echo "macOS 27 system: $SYS"; echo "macOS 27 data:   $DATA"
      echo "graphics-path: $(cat "$DATA/Library/NullMoth/bringup/graphics-path" 2>/dev/null || echo '?')"
      echo "build: $(/usr/libexec/PlistBuddy -c 'Print :ProductBuildVersion' "$SYS/System/Library/CoreServices/SystemVersion.plist" 2>/dev/null || echo '?')"
    } > "$OUT/summary.txt"
    sudo chown -R "$(id -u)" "$OUT" 2>/dev/null || true
    ( cd "$(dirname "$OUT")" && zip -qr "$OUT.zip" "$(basename "$OUT")" ) && echo && echo "Done: $OUT.zip"
    echo "It can contain your Mac's user name and host name. Look through it before you send it."
    ;;
  igpu-accel-dry)
    ACCEL=1
    check_bootargs
    igpu --dry-run
    ;;
  igpu-accel-apply)
    ACCEL=1
    check_bootargs
    if [ "$LEVEL3" = 1 ] && [ "$HASPIPE" != 1 ]; then
      echo "A config has nmxintel=3 without nmxfb_pipe=1. The kit's notes say the accelerator can then leave macOS 27 with a session that dies."
      read -r -p "Install the accelerator anyway? (y/N): " a
      case "$a" in y|Y) ;; *) echo "Nothing was changed."; exit 1;; esac
    elif [ "$LEVEL3" != 1 ]; then
      echo "No config has nmxintel=3, so the accelerator will serve apps only (no nmxfb_pipe needed). On the HD 5500 this is the setup that showed Metal as supported."
    fi
    igpu --apply
    ;;
  *)
    sed -n '2,/^#USAGE_END/p' "$0" | sed '$d'
    exit 1
    ;;
esac
