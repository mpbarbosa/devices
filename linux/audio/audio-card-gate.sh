#!/usr/bin/env bash
#
# audio-card-gate.sh - wait until nothing else can be probing the sound card,
# so this session's WirePlumber gets a complete picture of it.
#
# The failure this exists for, measured on tatooine (pipewire 1.6.2): the host
# comes up with the card on an input-only profile and "Dummy Output" as the
# only sink, so nothing can play, while the microphone works perfectly. A
# "systemctl --user restart pipewire pipewire-pulse wireplumber" cures it every
# time, and nothing else does.
#
# PipeWire's ALSA monitor checks each PCM for a holder before it creates the
# card, and when it finds one it waits and retries on an inotify watch of
# /dev/snd - which works: release the holder and the card appears by itself,
# correct, within a few seconds. The damage happens when the holder arrives
# *after* that check and before the ACP profile probe opens the PCM. The probe
# then cannot open the analog-output mapping, ACP drops every profile that
# contains it, and the card is left with capture only. It never re-probes, so
# the card stays broken long after the holder is gone: the playback PCM reads
# "closed" and nothing holds anything under /dev/snd, yet there is still no
# sink. That is why the state gives no clue what happened.
#
# On this host the holder is the login greeter. GDM's greeter runs its own
# pipewire, wireplumber and filter-chain, and both session managers start
# within 10-50 ms of each other and probe the same card; the greeter's stack
# then lives about 20 s, until the user logs in. The window is too narrow to
# lose often, which is what makes the failure intermittent.
#
# So the gate: do not let our WirePlumber probe the card while a sound server
# belonging to *another user* is alive, and not while the card's playback PCM
# is held. Process names are matched whole, never as substrings, and our own
# uid is skipped - otherwise a restart would wait for the pipewire it is
# restarting alongside.
#
# The seconds waited are printed on stdout; everything else goes to stderr.
# A timeout exits EX_BUSY and is meant to be ignored by the caller: having
# sound late beats having none, so the systemd drop-in prefixes the call with
# "-".

set -euo pipefail

# shellcheck source-path=SCRIPTDIR/..

_self=${BASH_SOURCE[0]}
_self=$(readlink -f -- "$_self" 2>/dev/null || printf '%s' "$_self")
ROOT_DIR=$(cd -- "$(dirname -- "$_self")/.." && pwd -P)
# shellcheck source=lib/common.sh
. "$ROOT_DIR/lib/common.sh"

VERSION=1.0.0
PROG=${0##*/}

# Seams, so the gate can be exercised against a fixture with no sound card.
PROC_ASOUND=${AUDIO_GATE_PROC_ASOUND:-/proc/asound}
PROC=${AUDIO_GATE_PROC:-/proc}
CARD=${AUDIO_GATE_CARD:-0}
# The analog playback PCM. On this host card 0 pcm0p is the one the speakers
# hang off; the HDMI PCMs (3, 7, 8, 9) probe fine either way, which is why the
# broken card keeps its HDMI profiles and loses only the analog ones.
PCM=${AUDIO_GATE_PCM:-pcm0p}
# Long enough to outlast a greeter waiting for a password, short enough that a
# host nobody logs into still gets its sound eventually.
TIMEOUT=${AUDIO_GATE_TIMEOUT:-90}
INTERVAL=${AUDIO_GATE_INTERVAL:-0.5}
# Whole process names (/proc/PID/comm), not command-line fragments.
SERVERS=${AUDIO_GATE_SERVERS:-pipewire pipewire-pulse wireplumber}

usage() {
    cat <<EOF
Usage: $PROG [options]

Wait until no other user's sound server is running and the card's playback
PCM is free, then print the seconds waited on stdout.

Options:
  -t, --timeout N  give up after N seconds (default $TIMEOUT)
  -c, --card N     ALSA card number (default $CARD)
  -n, --dry-run    report what the gate sees and exit without waiting
  -q, --quiet      print only the seconds waited, and warnings
  -h, --help       this help
  -V, --version    version

Exit codes:
  0 the card is clear to probe        2 bad usage
  3 no such card                      4 gave up waiting (caller should go on)

Examples:
  $PROG                    # wait, saying what it is waiting for
  $PROG -n                 # just say who is on the card right now
  $PROG -t 30 -q           # wait at most 30s, print only the seconds
EOF
}

# shellcheck disable=SC2034  # QUIET and DRY_RUN are read by lib/common.sh
while (( $# )); do
    case $1 in
        -t|--timeout) TIMEOUT=${2:?missing seconds}; shift 2 ;;
        -c|--card)    CARD=${2:?missing card number}; shift 2 ;;
        -n|--dry-run) DRY_RUN=1; shift ;;
        -q|--quiet)   QUIET=1; shift ;;
        -h|--help)    usage; exit "$EX_OK" ;;
        -V|--version) printf '%s %s\n' "$PROG" "$VERSION"; exit "$EX_OK" ;;
        --)           shift; break ;;
        *)            usage >&2; die -"$EX_USAGE" "unexpected argument: $1" ;;
    esac
done
(( $# == 0 )) || { usage >&2; die -"$EX_USAGE" "unexpected argument: $1"; }
[[ $TIMEOUT =~ ^[0-9]+$ ]] || die -"$EX_USAGE" "--timeout wants whole seconds: $TIMEOUT"
[[ $CARD =~ ^[0-9]+$ ]] || die -"$EX_USAGE" "--card wants a number: $CARD"

STATUS=$PROC_ASOUND/card$CARD/$PCM/sub0/status

# A sound server of another user, as "pid uid comm" records. Our own uid is
# skipped: on a restart our pipewire is alive by design and waiting for it
# would never finish.
foreign_servers() {
    local dir pid comm uid
    for dir in "$PROC"/[0-9]*; do
        pid=${dir##*/}
        [[ -r $dir/comm ]] || continue
        read -r comm <"$dir/comm" 2>/dev/null || continue
        local want found=0
        for want in $SERVERS; do
            [[ $comm == "$want" ]] && { found=1; break; }
        done
        (( found )) || continue
        uid=$(stat -c %u -- "$dir" 2>/dev/null) || continue
        [[ $uid == "$EUID" ]] && continue
        printf '%s%s%s%s%s\n' "$pid" "$DEVICES_FS" "$uid" "$DEVICES_FS" "$comm"
    done
}

# The playback PCM's holder, or nothing when it is free. A closed PCM's status
# file holds the bare word "closed" and carries no "state:" line at all, so an
# empty state means free, not unreadable.
pcm_holder() {
    local state owner
    [[ -r $STATUS ]] || return 1
    state=$(sed -n 's/^state: *//p' "$STATUS" 2>/dev/null) || true
    owner=$(sed -n 's/^owner_pid *: *//p' "$STATUS" 2>/dev/null) || true
    [[ -n $state ]] || return 1
    printf '%s%s%s\n' "${owner:-?}" "$DEVICES_FS" "$state"
}

cmdline_of() {
    local pid=$1 cmd=''
    [[ -r $PROC/$pid/cmdline ]] && cmd=$(tr '\0' ' ' <"$PROC/$pid/cmdline" 2>/dev/null)
    printf '%s' "${cmd:-?}"
}

# Everything standing between us and a clean probe, as lines for the log.
blockers() {
    local rec pid uid comm state
    while IFS=$DEVICES_FS read -r pid uid comm; do
        [[ -n $pid ]] || continue
        printf '%s\n' "sound server of uid $uid: $comm (pid $pid) $(cmdline_of "$pid")"
    done < <(foreign_servers)
    if rec=$(pcm_holder); then
        IFS=$DEVICES_FS read -r pid state <<<"$rec"
        printf '%s\n' "card $CARD $PCM is $state, held by pid $pid $(cmdline_of "$pid")"
    fi
}

if [[ ! -d $PROC_ASOUND/card$CARD ]]; then
    err "no card $CARD ($PROC_ASOUND/card$CARD does not exist)"
    info "  nothing to wait for; the ALSA monitor will pick the card up when the"
    info "  driver creates it."
    exit "$EX_NODEV"
fi

mapfile -t WAITING_ON < <(blockers)

if (( DRY_RUN )); then
    if (( ${#WAITING_ON[@]} == 0 )); then
        ok "card $CARD is clear to probe"
    else
        info "$(verb wait waited) for:"
        for line in "${WAITING_ON[@]}"; do info "  $line"; done
    fi
    printf '0\n'
    exit "$EX_OK"
fi

START=$SECONDS
if (( ${#WAITING_ON[@]} )); then
    info "holding off the card probe, waiting for:"
    for line in "${WAITING_ON[@]}"; do info "  $line"; done
fi

while (( ${#WAITING_ON[@]} )); do
    if (( SECONDS - START >= TIMEOUT )); then
        warn "gave up after ${TIMEOUT}s; probing the card anyway, which may leave it without an output profile"
        for line in "${WAITING_ON[@]}"; do warn "  still: $line"; done
        printf '%s\n' "$(( SECONDS - START ))"
        exit "$EX_BUSY"
    fi
    debug "still waiting: ${#WAITING_ON[@]} blocker(s)"
    sleep "$INTERVAL"
    mapfile -t WAITING_ON < <(blockers)
done

WAITED=$(( SECONDS - START ))
ok "card $CARD clear to probe after ${WAITED}s"
printf '%s\n' "$WAITED"
