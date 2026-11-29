# devices

Scripts for the devices I plug into this machine: a bash suite that sets up,
mounts and unmounts devices connected to Linux, plus the Windows-side material
for the same hardware on the same laptop booted the other way.

The tree is split by host platform, not by device:

```
linux/lib/common.sh                 logging, dry-run, privilege escalation, mount-table helpers
linux/lib/audio.sh                  microphone detection (ALSA capture, PipeWire, browser audio services)
linux/lib/kindle.sh                 Kindle detection (USB mass storage and MTP)
linux/lib/mpd218.sh                 AKAI MPD218 detection (ALSA MIDI port, USB presence)
linux/lib/printer.sh                printer detection (USB bus, mDNS, port sweep, IPP, OUI)
linux/kindle/kindle-mount.sh        mount a Kindle, print its mountpoint
linux/kindle/kindle-unmount.sh      flush and unmount a Kindle, optionally power it off
linux/mpd218/mpd218-config.sh       read, edit and write MPD218 presets over SysEx
linux/mpd218/mpd218-synth.sh        route the MPD218 into FluidSynth so it is audible
linux/mpd218/mpd218-drums.sh        put a classic drum kit on the pads, and play it
linux/printer/printer-find.sh       find a printer on the cable or the wifi, print its CUPS URI
linux/printer/printer-print.sh      send a file to the printer, titling the job after the file
linux/audio/mic-check.sh            say why a browser cannot hear the microphone, and fix it
windows/mpd218/first_preset.mpd218  Akai MPD218 pad preset, a sysex dump
windows/mpd218/midimon.ps1          print what a MIDI controller is actually sending
windows/clock/fix-clock-utc.ps1     stop the clock booting three hours fast
```

`linux/` needs bash 4.2 or newer; `udisksctl`, `gio`, `fusermount3` and an MTP
helper are used when present, never required. `windows/` needs PowerShell 5.1,
which ships with Windows.

## Kindle (Linux)

Kindles come in two flavours and the scripts handle both:

| Flavour | Models | How it appears |
| --- | --- | --- |
| USB mass storage | Basic, Voyage, Oasis, Paperwhite up to 11th gen | a vfat partition, e.g. `/dev/sdb1` |
| MTP | Scribe, Colorsoft, Paperwhite 2024 and later | no block device; needs a FUSE helper |

### Mount

```bash
./linux/kindle/kindle-mount.sh
```

The mountpoint is printed on stdout and everything else goes to stderr, so it
composes:

```bash
cp book.epub "$(./linux/kindle/kindle-mount.sh -q)/documents/"
```

Useful options:

```bash
./linux/kindle/kindle-mount.sh -w 30            # plug the cable in, then wait for it
./linux/kindle/kindle-mount.sh -m ~/mnt/kindle  # mount at a fixed path
./linux/kindle/kindle-mount.sh -r               # read-only
./linux/kindle/kindle-mount.sh -t mtp           # skip detection, force a flavour
./linux/kindle/kindle-mount.sh -M               # load usb-storage first, if needed
./linux/kindle/kindle-mount.sh -n               # dry run, change nothing
```

A mass-storage Kindle is mounted through `udisksctl` when possible, so no root
is needed; udisks picks the path, usually `/run/media/$USER/Kindle`, and the
script reports whichever it chose. Giving `-m` switches to `mount(8)`, which
needs `sudo` and defaults to `/media/$USER/<label>`. An MTP Kindle is mounted
with `jmtpfs`, `simple-mtpfs` or `go-mtpfs` under `$XDG_RUNTIME_DIR/kindle`; if
the desktop already mounted it through gvfs, that path is reported instead.

### Unmount

```bash
./linux/kindle/kindle-unmount.sh        # find it and unmount it
./linux/kindle/kindle-unmount.sh -e     # unmount, power the USB disk off, ready to unplug
./linux/kindle/kindle-unmount.sh -a     # unmount every Kindle mount found
./linux/kindle/kindle-unmount.sh -f     # lazy unmount as a last resort when busy
```

Always syncs before unmounting. When something still has files open, the
offending processes are listed (via `fuser` or `lsof`) instead of forcing the
unmount behind your back.

### If nothing is found

`kindle-mount.sh` reports what it saw on the USB bus and why it could not use
it. The common causes are a charge-only cable, a Kindle that has not been woken
and unlocked, a missing MTP helper, or the `usb-storage` kernel module not being
loaded — in which case a mass-storage Kindle is on the bus with no kernel driver
attached and no block device to mount:

```bash
sudo modprobe usb-storage
```

To make that stick across reboots:

```bash
echo usb-storage | sudo tee /etc/modules-load.d/usb-storage.conf
```

### Exit codes

| Code | Meaning |
| --- | --- |
| 0 | mounted / unmounted, or already in that state |
| 1 | failure |
| 2 | bad usage |
| 3 | no Kindle found |
| 4 | busy, something has files open |

### Environment

`KINDLE_MOUNTPOINT`, `KINDLE_LABEL`, `KINDLE_MOUNT_OPTIONS`, `NO_COLOR`,
`DEVICES_DEBUG=1` for the commands being run.

## AKAI MPD218 (Linux)

A pad controller rather than a storage device, so there is nothing to mount: it
is configured over SysEx. The heavy lifting is done by
[mungewell/mpd-utils](https://github.com/mungewell/mpd-utils) (GPL-2.0), which
is **not vendored here** -- it carries its own git history and a
machine-specific virtualenv. Clone it separately and point `MPD_UTILS_DIR` at
it:

```bash
git clone https://github.com/mungewell/mpd-utils.git ~/Documents/GitHub/mpd-utils
cd ~/Documents/GitHub/mpd-utils
uv venv .venv
uv pip install --python .venv/bin/python construct qprompt
```

`construct` is the only hard requirement. `qprompt` adds the interactive pad,
dial, division and swing editors; `music_essentials` (git only, not on PyPI)
adds the scale editor.

### Usage

```bash
./linux/mpd218/mpd218-config.sh port              # raw ALSA port, for amidi
./linux/mpd218/mpd218-config.sh seq               # sequencer address, for aconnect
./linux/mpd218/mpd218-config.sh backup            # all 16 presets into a dated dir
./linux/mpd218/mpd218-config.sh read 1 work.mpd218
./linux/mpd218/mpd218-config.sh dump work.mpd218
./linux/mpd218/mpd218-config.sh edit -P 1 -o new.mpd218 work.mpd218
./linux/mpd218/mpd218-config.sh write new.mpd218
```

`edit` passes its arguments straight to `mpd218.py`, so every upstream flag
works. The preset slot a file lands in is recorded inside the file; change it
with `edit -p N`. Writing to the slot currently selected takes effect at once.

`backup-2026-11-10/` holds this laptop's factory presets, read-only. Restore
with:

```bash
for f in linux/mpd218/backup-2026-11-10/preset_*.mpd218; do
    ./linux/mpd218/mpd218-config.sh write "$f"; sleep 1
done
```

### A classic drum kit

The presets this unit carries are no use for drumming. The VirtualDJ ones send
bank A on notes 0-15, and `chroma10` is chromatic over notes 36-83, which walks
the General MIDI percussion map in numerical order rather than musical order --
kick, side stick, snare, clap, snare, tom. Playable, but nothing lands where a
drummer's hands expect it.

```bash
./linux/mpd218/mpd218-drums.sh map      # see the layout, change nothing
./linux/mpd218/mpd218-drums.sh apply    # write it to preset 1
./linux/mpd218/mpd218-drums.sh play     # write it, then start the synth
```

`apply` only puts the preset on the device. The MPD218 has no sound engine, so
nothing is audible until a synth is listening -- which is the difference between
`apply` and `play`, and the usual reason freshly applied pads are silent.

Bank A is the kit, with the groove on the bottom row:

```
  13  49 Crash 1       14  51 Ride 1       15  53 Ride Bell    16  56 Cowbell
   9  41 Low Floor Tom 10  45 Low Tom      11  47 Mid Tom       12  50 High Tom
   5  37 Side Stick     6  39 Hand Clap     7  44 Pedal Hat      8  54 Tambourine
   1  36 Bass Drum      2  38 Snare         3  42 Closed Hat     4  46 Open Hat
```

Bank B holds the second kit voices and the hand percussion, bank C the rest of
the map. A and B together cover notes 35-66 exactly and C covers 67-81, so the
three banks between them reach every one of the 47 GM percussion sounds, with
one pad spare -- spent on a second kick, so a beat is always within reach. The
six dials send the CCs a GM synth actually responds to while a kit is playing
(volume, pan, reverb, chorus, cutoff, resonance), with bank 3 left on CC 20-25,
which GM assigns to nothing.

Everything is on MIDI channel 10, which General MIDI reserves for percussion,
so any GM synth plays it as a kit with no program change. That also means
`mpd218-synth.sh` needs no `--transpose`.

The preset is generated rather than edited: `mpd218.py`'s pad editor is
interactive, 48 pads of prompts, and this layout should be reproducible. The
549-byte dump is emitted byte by byte, which is also why there is no
`.mpd218` file for it in the repository -- the script is the source.

Pad 1 is bottom-left, counting up in rows, as on an MPC. The device cannot be
asked which pad is which, so that began as an assumption; it is measured on
this unit. Playing the pads under `aseqdump` returned all sixteen bank A notes
exactly as laid out above, on channel 10. A unit that disagrees puts the kit
upside down, which is the first thing to check:

```bash
aseqdump -p "$(./linux/mpd218/mpd218-config.sh seq)"
# hit the bottom-left pad; expect note 36 on channel 9 (aseqdump counts from 0)
```

`apply` replaces whatever is in that slot, and the device offers no undo, so
keep what is there first with `mpd218-config.sh read N old.mpd218`. What was in
slot 1 is `windows/mpd218/first_preset.mpd218`, and the factory set is in
`backup-2026-11-10/`.

### Device facts worth knowing

Two things the upstream README gets wrong on this hardware, both already
handled by the script:

- Presets are addressed `0x01`..`0x10`. Index `0x00` is **not** "current
  preset" on the MPD218 -- that is MPD226 behaviour. It answers with a short
  51-byte stub rather than a config.
- A bare `amidi -p PORT -S ... -r file` yields **597 bytes, not 549**: the ALSA
  port hands over buffered performance MIDI the first time it is opened and
  that gets prepended to the reply, silently corrupting the dump. The script
  drains the port first, then locates the reply by its `F0 47 00 34` header.

A valid preset dump is exactly 549 bytes. Card numbers move between reboots, so
the port is always resolved at run time and never stored.

`construct` 2.10.70 is used although upstream asks for 2.9; it parses and
re-emits a device dump byte-identically, which is the check that matters before
writing to hardware.

### No sound?

The MPD218 has no sound engine -- it only emits MIDI. Hearing nothing is normal,
and on this laptop there were two separate reasons for it:

1. **Nothing was listening.** `aconnect -l` showed the MPD218 with no
   `Connecting To:` line, and no softsynth was installed.
2. **The notes were inaudible.** The presets this unit shipped with run notes
   0-47 on channel 1, so bank A is 0-15 (C-1 to D#0) -- below most instrument
   ranges and at the bottom edge of hearing. Banks B and C climb into audible
   territory, but a conventional MPC mapping starts bank A at note 36 (C2),
   which is what `--transpose 36` restores.

`mpd218-synth.sh` handles both. It starts FluidSynth and connects the
controller to it, and where the notes are out of range it can shift them with
FluidSynth's own MIDI router, leaving the presets on the device untouched:

```bash
sudo apt install fluidsynth          # one-off; the GM SoundFont is already present
./linux/mpd218/mpd218-synth.sh       # Ctrl-C to stop
```

It runs in the foreground and prints what it chose, then hands over to
FluidSynth's own command shell:

```
device    20:0
soundfont /usr/share/sounds/sf2/default-GM.sf2
transpose 0 semitones
audio     pipewire
connected 20:0 -> 128:0
hit the pads. Ctrl-C to stop.
```

Verified on this laptop: `pw-link -l` shows `FluidSynth:output_FL/FR` wired to
`alsa_output...analog-stereo`, and drum hits sent into the synth with
`aplaymidi` reach the speakers.

FluidSynth 2.4.8 prints four `GLib-GObject-CRITICAL` assertion warnings at
startup. They are harmless, and come from its own option handling.

The audio driver is `pipewire` by default, with no probe and no fallback list.
That is deliberate: there is no string that reliably means the driver opened.
FluidSynth announces each one differently -- `Using PipeWire audio driver` but
`Using PulseAudio driver` -- and the ALSA driver announces nothing at all while
still working, so an earlier version of this script that guessed from those
messages got it wrong in both directions. If there is no sound, pass
`--audio pulseaudio` or `--audio alsa`; FluidSynth's own complaint is clearer
than anything this script could infer.

The synth is left in the foreground on purpose: given `-i` (no shell) and no
MIDI file to play, FluidSynth has nothing to do and exits immediately, so its
command shell is what keeps it alive. The ALSA connection is therefore made by
a helper forked before the synth is `exec`'d, which waits for the synth's
sequencer port to appear.

Nothing is transposed by default, because **the MPD218 gives no way to ask
which preset is selected** -- sysex index `0x00` is not "current preset" on this
model -- so a blind shift would break whichever presets are already in range:

| Preset on the device | Pads send | Transpose needed |
| --- | --- | --- |
| `chroma10` (`windows/mpd218/first_preset.mpd218`) | notes 36-83, channel 10 | none; channel 10 is the GM drum map, so it is a kit |
| the VirtualDJ presets in `backup-2026-11-10/` | notes 0-47, channel 1 | `--transpose 36`, which lifts the preset to 36-83 and bank A to C2..D#3 |

A preset covers all 48 pads -- 16 pads across banks A, B and C as one chromatic
run -- so these ranges are three banks wide, not one: `chroma10` puts bank A at
36-51, B at 52-67 and C at 68-83. Only its last two pads land above the GM
percussion map, which ends at 81, and so stay silent on a drum kit.

So if the pads are silent, pass `--transpose 36`. If nothing is audible at all,
the audio driver is the thing to change rather than the transpose -- see the
note on `--audio` above.

The shift lives in the synth rather than in a preset deliberately: writing a
preset would replace a slot on the device, and in the VirtualDJ mapping the note
numbers are control identifiers rather than pitches, so transposing them there
would break the mapping instead of fixing the sound.

> Slot 1 on this unit now holds `chroma10`, not the VirtualDJ preset it shipped
> here with. `backup-2026-11-10/preset_01.mpd218` is the only remaining copy of
> the original, which is why the backup is checked in read-only.

To see whether the hardware is sending anything at all, independent of audio:

```bash
aseqdump -p "$(./linux/mpd218/mpd218-config.sh -q seq)"   # Ctrl-C to stop
```

## Printers (Linux)

```bash
./linux/printer/printer-find.sh          # the cable, then the wifi
```

It looks on the USB bus first, then over mDNS, and only sweeps the subnet
when neither found anything. On success the CUPS device URI goes to stdout
and the report to stderr, so it composes:

```bash
lpadmin -p office -E -v "$(./linux/printer/printer-find.sh -q)" -m everywhere
```

Nothing is configured for you: the script never calls `lpadmin`, so adding a
queue stays something you asked for. A typical report:

```
HP Smart Tank 510 series
  attached   USB 03f0:1954, serial BR17E4F195
  interfaces printer class, IPP-over-USB, bidirectional
  published  127.0.0.1:60000 by ipp-usb, as "HP Smart Tank 510 series"
  found by   usb 3-4, mdns _uscan._tcp, mdns _ipp._tcp
  state      idle, accepting jobs
  ink        cyan 100%  magenta 100%  yellow 100%
  cups       queue HP_Smart_Tank_510_series_6E0508_USB is already configured
```

Useful options:

```bash
./linux/printer/printer-find.sh -U               # is it on the cable?
./linux/printer/printer-find.sh -a               # any make, not just HP
./linux/printer/printer-find.sh -w 120           # plug it in or wake it, then wait
./linux/printer/printer-find.sh -s               # sweep even if mDNS answered
./linux/printer/printer-find.sh -S 10.0.0.0/24   # sweep another subnet
./linux/printer/printer-find.sh -n               # print the scan plan, probe nothing
```

### Printing a file

```bash
./linux/printer/printer-print.sh ~/Downloads/física.pdf
```

The long-hand form of the one-liner it replaces:

```bash
lp -d HP_Smart_Tank_510_series_6E0508_USB -t "física.pdf" ~/Downloads/física.pdf
```

Both submit the same job. The difference is that the script works out the
two things the one-liner hardcodes: the destination comes from `lpstat`, and
the title comes from the file's name.

The queue name is worth asking for every time because it is not stable. CUPS
derives it from what the printer advertises — model, serial, how it is
attached — so it changes when the printer is renamed, moved from the cable to
the wifi, or re-added, and the hardcoded line then fails with "The printer or
class does not exist" while the printer sits there working.

Which queue, when none is named: `--dest`, then `$PRINTER_DEST`, then the
CUPS default, then the only queue — and, failing that, the only queue that is
*taking jobs*. That last rule is what makes this host work unprompted: it has
collected more than one queue for the one printer — the USB one, and a stale
`ipps://` one left behind from the wifi that sits there disabled and refusing
jobs.

A default destination can outlive the queue it names, which is also this host's
state: `lpstat -d` still points at a queue that has since been removed. A
destination you *name* is honoured or refused, but an inferred one that no
longer exists is reported and dropped rather than being allowed to veto a
working printer.

```
printing to HP_Smart_Tank_510_series_6E0508_USB, the only queue of 2 that is taking jobs
sent "física.pdf" to HP_Smart_Tank_510_series_6E0508_USB as job HP_Smart_Tank_510_series_6E0508_USB-42
```

A queue that is *disabled* still takes the job and holds it, which is a
legitimate thing to want, so that only warns. A queue that is *not accepting*
rejects it, so that refuses before anything is submitted. Nothing here
configures anything: no queue is created, no default is set, no option is made
permanent.

stdout carries the job ids and nothing else, so a job can be followed or
called off:

```bash
cancel "$(./linux/printer/printer-print.sh -q report.pdf)"
```

Useful options:

```bash
./linux/printer/printer-print.sh -L                      # what can I print to?
./linux/printer/printer-print.sh -2 -m A4 report.pdf     # duplex, A4
./linux/printer/printer-print.sh -d office -P 1-4 a.pdf  # pages 1-4 of a named queue
./linux/printer/printer-print.sh -# 3 notes.pdf          # three copies
./linux/printer/printer-print.sh -R label.prn            # raw, no filtering
./linux/printer/printer-print.sh -n *.pdf                # print the lp commands, submit nothing
pandoc notes.md -o - | ./linux/printer/printer-print.sh - # from a pipe
```

`-n` is `--dry-run`, as everywhere in this suite, and so is deliberately not
`lp`'s number-of-copies flag; copies are `-#`, as in `lpr(1)`. Exit codes are
the suite's: `2` bad usage, `3` no queue to print to, `1` the printing system
refused the job.

### A cabled printer is a network printer

USB printer-class protocol `04` is IPP-over-USB, and `ipp-usb` republishes
such a printer as an IPP service on loopback — advertised over mDNS, with
the USB serial in its TXT record. So the same unit shows up on the bus and
at `127.0.0.1`, and the `usb_SER` key is what proves they are one printer;
it is reported once, with the IPP URI preferred over `usb://` because IPP is
driverless and reports state and ink levels back.

That is also why plugging a modern HP in needs no driver and no setup:
`cups-browsed` sees the advert and creates the queue by itself. Which is
what happened here — `lpstat -v` had no destinations before the cable went
in and an `implicitclass://` queue a moment after.

### If nothing is found

The script says what it *did* see rather than only that it failed: whether
anything on the bus claims the printer class, whether `avahi-daemon` is
running at all (an empty browse otherwise means nothing), how many addresses
answered recently, and anything that responded on a printer port without
looking like a printer. Then the five causes that look identical from the
host, in the order worth checking: a charge-only USB cable, a printer asleep
off-network, the wrong SSID, the guest network, and client isolation on the
router.

### Exit codes

| Code | Meaning |
| --- | --- |
| 0 | at least one printer found |
| 1 | failure |
| 2 | bad usage |
| 3 | no printer found |

### Environment

`PRINTER_SUBNET`, `PRINTER_PORTS`, `PRINTER_MDNS_TYPES`,
`PRINTER_NAME_PATTERN`, `PRINTER_SCAN_MAX_HOSTS`, `PRINTER_JOBS`,
`PRINTER_PROBE_TIMEOUT`, `PRINTER_SYSFS_USB`, `PRINTER_OUI_FILE`.
`avahi-utils`, `curl`, `ipptool` and `ieee-data` are all used when present
and never required — without `avahi-utils` the mDNS path is skipped and the
sweep does the work; without `ipptool` the state and ink lines are omitted.

## Microphone (Linux)

```bash
./linux/audio/mic-check.sh          # what is wrong, if anything
./linux/audio/mic-check.sh --fix    # and repair a stale browser audio service
```

It checks the path a browser's microphone request takes, bottom up: a
capture device the kernel exposes, the PulseAudio-protocol server
(`pipewire-pulse`), a default source that is neither muted nor too quiet,
and each browser audio service still connected to that server. On success
the default source's name goes to stdout. A healthy report:

```
capture    ALC3204 Analog (pcm 00-00)
server     pipewire-pulse, pid 70410, up 1d 08h
source     Built-in Audio Analog Stereo, volume 0.80
browser    claude-desktop audio service, pid 1146207, up 3h 08m: connected
browser    chrome audio service, pid 1407801, up 2m 32s: connected
```

### "Requested device not found" with a working microphone

The fault this script was written for. Chrome, Chromium and every Electron
app keep their sound-server connection in a separate *audio service*
process. When `pipewire-pulse` restarts, that process can be left holding
nothing, and from then on every page in that browser sees no microphone and
no loudspeaker: `getUserMedia` fails with `NotFoundError`, "Requested device
not found", while every other program records fine. The browser does not
recover by itself and shows no sign of why.

Measured on this laptop (Latitude 5450): Chrome's audio service had started
at 15:24, `pipewire-pulse` restarted at 15:32, and more than a day later the
service still held no connection to `/run/user/1000/pulse/native` — with the
site's microphone permission granted and the built-in microphone recording
in every other program.

`--fix` stops only that process. The browser starts a fresh, connected one
the next time a page asks for sound, so the tabs stay open; reload the page
that failed. By hand, the same thing is:

```bash
pkill -f 'chrome.*utility-sub-type=audio.mojom.AudioService'
```

Volumes and default devices are reported, never changed. The two that
mattered here:

```bash
wpctl set-volume @DEFAULT_AUDIO_SOURCE@ 0.8   # it was at 0.35, low for speech recognition
wpctl status                                  # which source and sink are the defaults
```

This laptop's built-in microphone is the Realtek ALC3204's analog "Internal
Mic", so it works under `snd_hda_intel`; it is not a digital array that would
need the SOF driver. And with an external monitor on HDMI the only sink
listed is the monitor's, so sound goes there and not to the laptop speakers.

### Exit codes

| Code | Meaning |
| --- | --- |
| 0 | the path is whole (warnings, such as a quiet source, do not change this) |
| 1 | a fault was found and not fixed: no sound server, a muted source, a stale audio service |
| 2 | bad usage |
| 3 | no capture device, or no default source |

### Environment

`AUDIO_MIN_VOLUME` (default `0.5`) is the level below which the source is
called too quiet. `AUDIO_PROC_ASOUND`, `AUDIO_PULSE_SOCKET`,
`AUDIO_PULSE_SERVERS` and `AUDIO_SERVICE_ARG` exist for testing. `wpctl`
(wireplumber) and `ss` (iproute2) are used when present and never required —
without `ss` a service's connection cannot be checked, and only one that
started before the sound server's last restart is flagged.

## Windows

PowerShell 5.1, one directory per device plus host configuration that belongs
to no device. Each script carries a `-?` help block, and anything with side
effects takes `-WhatIf`, which is the `-n` of the bash half.

### MPD218

`first_preset.mpd218` is the pad preset: all 48 pads on notes 36-83, MIDI
channel 10 -- banks A, B and C at 36-51, 52-67 and 68-83. It is a sysex dump,
kept `binary` in `.gitattributes` so git never rewrites the bytes.

```powershell
.\windows\mpd218\midimon.ps1                    # 30 s, first MPD218 port
.\windows\mpd218\midimon.ps1 -Seconds 60 -Show 100
.\windows\mpd218\midimon.ps1 -Device 'nanoKEY2'
```

`midimon.ps1` opens the MIDI input port through winmm and logs what arrives,
independently of any DAW — which is how to tell what the hardware transmits
from what an editor claims it transmits. The two usually disagree: the editor's
`File > Save` writes a file and nothing else, so a preset only reaches the pads
through `File > Send To Hardware`, and the unit's PAD BANK button then shifts
the whole range anyway (bank C sends 68-83). Because opening the port only
succeeds when nothing else holds it, a `MMSYSERR_ALLOCATED` failure is itself
the answer when a DAW has grabbed the device.

### Clock

```powershell
.\windows\clock\fix-clock-utc.ps1 -WhatIf   # show every change, make none
.\windows\clock\fix-clock-utc.ps1           # elevated shell required
```

On a machine that dual-boots, Linux keeps the real-time clock in UTC, the
systemd default, while Windows assumes it holds local time. Windows therefore
reads the UTC hour off the hardware and believes it is local, so the clock boots
exactly three hours fast here and the desktop shows UTC.

The script sets `RealTimeIsUniversal` so Windows agrees with Linux about what
the RTC means, and repairs `w32time`, which ships pointed at `time.windows.com`
alone with a 4.5 hour poll interval: it adds NTP.br stratum 1 and polls hourly.
The opposite fix, `timedatectl set-local-rtc 1` on the Linux side, is
deliberately not used — a local-time RTC has no way to express a DST change.

A Windows feature update can reset `RealTimeIsUniversal`. If the clock is ever
exactly three hours fast again, check that value before suspecting the timezone,
which was never wrong.
