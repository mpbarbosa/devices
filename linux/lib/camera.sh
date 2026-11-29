#!/usr/bin/env bash
#
# lib/camera.sh - detection for video capture devices (webcams).
#
# Pure detection: every helper prints records and none of them opens the
# camera or launches anything. Fields are separated by $DEVICES_FS, never a
# tab, so an empty field cannot shift the later fields left.
#
# A camera is unlike the other devices in this suite: there is nothing to
# mount and nothing to configure, so the whole job is working out which node
# is the camera a human means - and on a modern laptop that is not obvious.
#
# The central domain fact: ONE webcam presents FOUR /dev/video* nodes, and
# only one of them is the camera anybody wants. Measured on the Integrated
# Webcam FHD in this host (vendor 0bda, product 5586, one serial for all
# four nodes):
#
#   /dev/video0   ID_V4L_CAPABILITIES=:capture:   MJPG, YUYV   <- the camera
#   /dev/video1   ID_V4L_CAPABILITIES=:           no formats   metadata
#   /dev/video2   ID_V4L_CAPABILITIES=:capture:   GREY only    infrared
#   /dev/video3   ID_V4L_CAPABILITIES=:           no formats   metadata
#
# Two separate traps are hiding in that table.
#
# The metadata nodes are not capture devices at all. UVC registers a second
# node per stream to carry per-frame metadata, and opening it yields no
# image. udev labels them: ID_V4L_CAPABILITIES is ":capture:" for a real
# capture node and bare ":" for metadata, which is what camera_capture_nodes
# filters on. The node numbers interleave, so "the lowest /dev/video*" is
# right here only by luck and "video1" is wrong on every such webcam.
#
# The infrared sensor is the harder one, because udev calls it a capture
# node too - correctly, it does capture. It is the face-recognition camera,
# it offers GREY (8-bit greyscale) and nothing else, and software that opens
# it shows a dim grey picture that looks exactly like a broken webcam. No
# udev property distinguishes it; the two differ only in the pixel formats
# they enumerate, which needs a VIDIOC_ENUM_FMT ioctl that bash cannot make.
# So camera_node_kind asks v4l2-ctl (package v4l-utils) when it is
# installed, and otherwise reports "unknown": the kind field says "colour"
# or "ir" only when the formats were measured, never when they were guessed.
#
# What is left without v4l2-ctl is order. Both nodes share one serial, and
# the colour camera sits on the lower USB interface (here :1.0 against
# :1.2) because UVC puts the primary stream first. camera_capture_nodes
# emits its records in that order, so "the first unknown node" is the best
# guess at the colour camera - but that is a caller's inference to make and
# to label as one, not a kind this library claims to have read.
#
# None of this reaches GNOME Camera, which takes no device argument: it gets
# its camera list from PipeWire through the org.freedesktop.portal.Camera
# portal and offers a switcher in its own UI. Detection here is therefore
# for diagnostics - telling "no camera attached" apart from "camera attached
# but only the infrared sensor answers" - and for callers like ffmpeg that
# do need a node path.

[[ -n ${DEVICES_CAMERA_LIB:-} ]] && return 0
DEVICES_CAMERA_LIB=1

# Overridable so detection can be pointed at a fixture (see CLAUDE.md).
CAMERA_SYSFS_V4L=${CAMERA_SYSFS_V4L:-/sys/class/video4linux}
CAMERA_DEV_DIR=${CAMERA_DEV_DIR:-/dev}

# GNOME Camera ships as the binary "snapshot" (Debian package
# gnome-snapshot, desktop id org.gnome.Snapshot). gnome-snapshot is listed
# too because the binary has been named both ways across distributions.
CAMERA_APPS=${CAMERA_APPS:-'snapshot gnome-snapshot'}
CAMERA_APP_ID=${CAMERA_APP_ID:-org.gnome.Snapshot}
CAMERA_APP_NAME=${CAMERA_APP_NAME:-GNOME Camera}

# ------------------------------------------------------------------- nodes

# Print one record per /dev/video* node, whether it captures or not:
#
#   node<FS>caps<FS>name<FS>serial<FS>devpath
#
# caps is the raw udev ID_V4L_CAPABILITIES string (":capture:" for a real
# capture node, ":" for a metadata node, empty when udevadm is unavailable).
camera_video_nodes() {
    local dir base node name caps serial devpath props fs=$DEVICES_FS
    [[ -d $CAMERA_SYSFS_V4L ]] || return 0
    for dir in "$CAMERA_SYSFS_V4L"/video*; do
        [[ -d $dir ]] || continue
        base=${dir##*/}
        node=$CAMERA_DEV_DIR/$base
        name=''
        [[ -r $dir/name ]] && IFS= read -r name < "$dir/name"
        caps='' serial='' devpath=''
        if have udevadm; then
            props=$(udevadm info --query=property --name="$node" 2>/dev/null) || props=''
            caps=$(printf '%s\n' "$props" | sed -n 's/^ID_V4L_CAPABILITIES=//p')
            serial=$(printf '%s\n' "$props" | sed -n 's/^ID_SERIAL_SHORT=//p')
            devpath=$(printf '%s\n' "$props" | sed -n 's/^ID_PATH=//p')
        fi
        printf '%s\n' "$node$fs$caps$fs$name$fs$serial$fs$devpath"
    done
}

# Seconds a format probe may take. A driver that stalls in VIDIOC_ENUM_FMT
# would otherwise stall every caller that classifies nodes.
CAMERA_PROBE_TIMEOUT=${CAMERA_PROBE_TIMEOUT:-3}

# The pixel formats a node enumerates, space separated, upper case fourccs.
# Returns 1 when they could not be read - v4l2-ctl missing, failing or timing
# out - since bash cannot make the ioctl itself. Empty output with status 0
# is a real reading: the node enumerates no capture format.
camera_node_formats() {
    local node=$1 out
    local -a probe=(v4l2-ctl --device "$node" --list-formats)
    have v4l2-ctl || return 1
    have timeout && probe=(timeout "$CAMERA_PROBE_TIMEOUT" "${probe[@]}")
    out=$("${probe[@]}" 2>/dev/null) || return 1
    printf '%s\n' "$out" | sed -n "s/.*'\\([A-Za-z0-9]\\{4\\}\\)'.*/\\1/p" | tr '\n' ' '
}

# "colour", "ir" or "unknown" for one capture node.
#
# Measured, never inferred: a node offering only GREY is the infrared
# sensor and anything else with formats is colour. When the formats cannot
# be read the answer is "unknown" - an earlier version guessed "ir" for
# every capture node after the first on a unit, which is a claim about the
# formats made without reading them.
camera_node_kind() {
    local node=$1 fmts
    if ! fmts=$(camera_node_formats "$node"); then
        printf 'unknown'
        return 0
    fi
    fmts=${fmts% }
    [[ -z $fmts ]] && { printf 'unknown'; return 0; }
    # Greyscale as the ONLY format is the infrared sensor; greyscale
    # among several is just one mode of a colour camera.
    case ${fmts// /} in
        GREY|Y800) printf 'ir' ;;
        *)         printf 'colour' ;;
    esac
}

# True when a node udev could not describe is still a capture candidate.
#
# Without udevadm the capability string is missing, and accepting every
# character device lets a UVC metadata node through to ffmpeg. Two other
# readings separate them. sysfs numbers the nodes of one stream by "index":
# the capture node is 0 and its metadata node 1 - measured on both streams of
# this webcam. And v4l2-ctl, when present, shows a metadata node enumerating
# no capture format at all.
camera_node_may_capture() {
    local node=$1 dir=$2 index fmts
    [[ -c $node ]] || return 1
    if [[ -r $dir/index ]]; then
        IFS= read -r index < "$dir/index" || index=''
        [[ -z $index || $index == 0 ]] || return 1
    fi
    if fmts=$(camera_node_formats "$node"); then
        [[ -n ${fmts// /} ]] || return 1
    fi
    return 0
}

# Print one record per real capture node, infrared included:
#
#   node<FS>kind<FS>name<FS>serial<FS>devpath
#
# kind is "colour", "ir" or "unknown"; see camera_node_kind.
#
# Records come out in USB interface order (by ID_PATH, then by node number
# compared as a version, so video2 precedes video10). Within one unit that
# puts the primary stream first, which is the only basis left for choosing
# between nodes whose kind could not be measured.
camera_capture_nodes() {
    local node caps name serial devpath kind fs=$DEVICES_FS
    while IFS=$DEVICES_FS read -r node caps name serial devpath; do
        if [[ -n $caps ]]; then
            [[ $caps == *capture* ]] || continue
        else
            camera_node_may_capture "$node" "$CAMERA_SYSFS_V4L/${node##*/}" || continue
        fi
        kind=$(camera_node_kind "$node")
        printf '%s\n' "$node$fs$kind$fs$name$fs$serial$fs$devpath"
    done < <(camera_video_nodes) | sort -t"$fs" -k5,5 -k1,1V
}

# The node a human means: the first capture node that is not the infrared
# sensor. Prints nothing and returns 1 when there is no such node.
camera_primary_node() {
    local node kind fallback=''
    while IFS=$DEVICES_FS read -r node kind _; do
        case $kind in
            colour)  printf '%s\n' "$node"; return 0 ;;
            unknown) [[ -n $fallback ]] || fallback=$node ;;
        esac
    done < <(camera_capture_nodes)
    [[ -n $fallback ]] || return 1
    printf '%s\n' "$fallback"
}

# True when any capture node exists at all, infrared included. Separates
# "no camera attached" from "camera attached but only the IR sensor".
camera_any_capture_node() {
    local node
    while IFS=$DEVICES_FS read -r node _; do
        [[ -n $node ]] && return 0
    done < <(camera_capture_nodes)
    return 1
}

# ------------------------------------------------------------------- the app

# Print the argv that launches GNOME Camera, one word per line, so a caller
# can read it with mapfile. Returns 1 when the app is not installed.
#
# A plain binary is preferred over the flatpak: the flatpak needs its own
# camera permission, and a host install already has the portal.
camera_app_argv() {
    local app
    for app in $CAMERA_APPS; do
        if have "$app"; then
            printf '%s\n' "$app"
            return 0
        fi
    done
    if have flatpak && flatpak info "$CAMERA_APP_ID" >/dev/null 2>&1; then
        printf '%s\n%s\n%s\n' flatpak run "$CAMERA_APP_ID"
        return 0
    fi
    return 1
}

# The pids of a running GNOME Camera, one per line; nothing when none runs.
#
# Matched on what the app is, never on how it was launched. For the flatpak
# the launcher binary is "flatpak", which every other flatpak app shares, so
# the instance is asked of flatpak itself by application id; its child-pid
# is the app inside the sandbox rather than the bwrap wrapper around it.
camera_app_pids() {
    local launcher=$1 app
    if [[ ${launcher##*/} == flatpak ]]; then
        have flatpak || return 0
        flatpak ps --columns=application,child-pid 2>/dev/null |
            while read -r app pid; do
                [[ $app == "$CAMERA_APP_ID" && $pid =~ ^[0-9]+$ ]] && printf '%s\n' "$pid"
            done
        return 0
    fi
    pgrep -x -- "${launcher##*/}" 2>/dev/null || true
}

# The applications streaming video through PipeWire right now, one name per
# line - who to close when PipeWire is what holds a node. Read from the
# Streams block of the Video section of `wpctl status`, where each client
# is a numbered line (`87. org.gnome.Snapshot`) above its indented ports.
camera_pipewire_video_clients() {
    have wpctl || return 0
    wpctl status 2>/dev/null | awk '
        /^[^ ]/            { video = ($1 == "Video") ; streams = 0; next }
        video && /Streams:/ { streams = 1; next }
        video && streams && /^ +[0-9]+\. / {
            # a client sits one level shallower than the ports under it
            match($0, /^ +/)
            if (!depth || RLENGTH <= depth) { depth = RLENGTH; print $2 }
        }'
}

# Whether GNOME Camera can reach the camera through the portal:
#   0  the portal is on the session bus and offers the Camera interface
#   1  no portal on the session bus at all
#   2  a portal, but no org.freedesktop.portal.Camera in it
#
# Owning the bus name is not enough: a portal built or configured without
# its camera backend answers to its name and still cannot hand out a
# camera. Introspection lists the interfaces actually offered, and it
# activates the portal if the bus knows how, which is what the app would do.
camera_portal_status() {
    local out
    have gdbus || return 0   # cannot tell; do not claim a fault
    out=$(gdbus introspect --session \
            --dest org.freedesktop.portal.Desktop \
            --object-path /org/freedesktop/portal/desktop 2>/dev/null) || return 1
    [[ $out == *"interface org.freedesktop.portal.Camera "* ]] || return 2
}

# True when this user may open the video nodes at all. Permission is by
# group on every distribution that ships uaccess rules, so a user outside
# "video" with no seat gets EACCES on open and no useful error from the app.
camera_user_can_open() {
    local node=$1
    [[ -r $node && -w $node ]]
}

# True when there is a graphical session to put a window on.
camera_display_available() {
    [[ -n ${WAYLAND_DISPLAY:-} || -n ${DISPLAY:-} ]]
}
