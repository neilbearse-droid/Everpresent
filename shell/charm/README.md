# Shell charm (USB)

The Waveshare ESP32-S3 1.8" AMOLED board, plugged into a Mac with USB-C, used as
a second Shell device. You tap it and talk, check the transcript on its screen,
tap **Ask**, and read the answer there.

```
charm ──USB──▶ bridge (python -m shell_charm, on the Mac) ──HTTP──▶ Shell service
```

- **Firmware** (`firmware/shell_charm/`) draws the screens, records from the
  board's mic, and speaks a small framed protocol over USB (`protocol.h`).
- **Bridge** (`shell_charm/`) pairs with the service like the watch does and
  turns charm messages into the same API calls: upload, review, ask, retry,
  discard. It is a separate process, so the service never imports pyserial.
- The service is unchanged. Whisper, the agents and the daily Claude cap all
  apply.

## Status

| Check | Result |
|---|---|
| Bridge tests against the real service in-process (fixture Whisper, mock Claude), portraits included | pass |
| `protocol.h` compiled with g++ and checked against the Python codec | pass |
| Firmware compiles for ESP32-S3, no warnings in our code | pass |
| Runs on the board, mic level, touch, screen | **not tested yet** |

## On the Mac

You need Python 3.11 or later and ffmpeg (`brew install python@3.12 ffmpeg`). Only one program can use the USB
port at a time, so close `screen` or the Arduino serial monitor first.

**1. Back up the board (about 3 minutes).** Copies all 16 MB of flash to
`~/ShellService/charm-backups/`. `flash` refuses to run until a backup exists.

```bash
shell/scripts/charm.sh backup
```

**2. Flash the Shell firmware (under a minute).** It checks the files against
`firmware/dist/SHA256SUMS` first.

```bash
shell/scripts/charm.sh flash
```

**3. Try it in demo mode.** One command starts a demo service, pairs the
charm and runs the bridge. Ctrl-C stops all of it.

```bash
shell/scripts/charm.sh demo
```

In demo mode the transcript is always a sample sentence and replies are marked
**MOCK REPLY**: it tests the screen, touch, microphone and cable, not your voice.

**If anything is off:** `shell/scripts/charm.sh doctor` checks Python, ffmpeg,
the USB port, the backup, the art folder and the pairing, and says what to fix.

**With the real service** (your config, Whisper, Claude), pair once and run:

```bash
(cd shell/service && .venv/bin/python -m shell_service pair)   # prints a code
shell/scripts/charm.sh pair http://127.0.0.1:8443 ABCD-EFGH
shell/scripts/charm.sh run
```

The dot in the charm's top bar turns green when it can reach the service.
Tap the circle to talk, swipe left or right to change agent, tap again to stop.
On an answer, **Follow up** records a question in the same conversation (the
agent sees the last four exchanges); **Done** ends the conversation.

## Agent portraits (optional)

Put one image per agent in `~/ShellService/art/`, named after the agent:
`splinter.png`, `leonardo.png`, `donatello.png`, `michelangelo.png`,
`raphael.png`, `karai.png`, `slash.png` (PNG, JPG or WebP). Square works best;
anything else is fitted on black.

The art stays on your Mac. It isn't in the repository or the firmware: the
bridge shrinks each image to 160 × 160 and sends it over USB whenever the charm
connects. To see new art, restart `charm.sh run`. Agents without an image keep
their coloured circle. (Set `SHELL_CHARM_ART` to use a different folder.)

## Put the Waveshare demo back

```bash
shell/scripts/charm.sh restore ~/ShellService/charm-backups/charm-YYYYMMDD-HHMMSS.bin
```

If the backup is lost, Waveshare publishes factory images in
[`waveshareteam/ESP32-S3-Touch-AMOLED-1.8`](https://github.com/waveshareteam/ESP32-S3-Touch-AMOLED-1.8/tree/main/firmware).
Pick the one for your board: **V1** (SH8601 screen, FT3168 touch, the one in the
Amazon listing) uses `…_FactoryOnly_20260915.bin`; **V2** (CO5300, CST820) uses
`…_FactoryOnly_20261118.bin`. Each is a full image written at `0x0`, so
`charm.sh restore FILE` works for both.

If the board stops showing up on USB, unplug it, hold its **BOOT** button while
plugging the cable back in, let go, then run the command again. That starts the
chip's built-in loader, which flashing can always reach.

## Rebuilding the firmware

The prebuilt files in `firmware/dist/` came from arduino-cli with the
arduino-esp32 core 3.3.11 and these settings:

```
FQBN  esp32:esp32:esp32s3:FlashSize=16M,PartitionScheme=app3M_fat9M_16MB,PSRAM=opi,CDCOnBoot=cdc
libs  Waveshare's examples/arduino/libraries (GFX_Library_for_Arduino 1.6.4,
      Arduino_DriveBus, Adafruit_XCA9554, Adafruit_BusIO) + U8g2_Arduino 2.37.1
```

All code is in `charm.cpp`; the `.ino` is empty so Arduino's prototype
generator has nothing to trip on. Offsets are in `firmware/dist/flash_args`.
`es8311.*` are Espressif's codec driver from Waveshare's examples (Apache-2.0).
The fonts are u8g2 subsets of Adobe's Helvetica BDFs from X11.

## USB protocol

`A5 5A | type | length (2 bytes, little-endian) | payload | XOR of type, length and payload`

- `M` — a message: UTF-8 fields separated by `0x1F`, e.g. `REC donatello`.
- `A` — audio: 16 kHz, 16-bit, stereo (the bridge keeps the louder channel).
- `P` — portrait bytes, Mac to charm: a 4-byte offset, then RGB565 pixels,
  between the messages `ART id w h` and `ARTEND id`. The bridge sends one frame at a time and waits for the charm to answer `ARTNEXT`, so a 50 KB portrait never overruns the charm's USB buffer.

Payloads are at most 4096 bytes. Bad frames are skipped and the parser resyncs
on the next `A5 5A`.
