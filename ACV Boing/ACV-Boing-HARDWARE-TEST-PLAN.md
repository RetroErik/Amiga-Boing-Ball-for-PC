# ACV-Boing Hardware Test Plan

## Build Artifact

Build `ACV-Boing.asm` with NASM and load `bin/ACVBoing.COM` on the 12 MHz 286
with the ACV-1030 installed. Do not use an Olivetti PC1 as the final hardware
target: the test relies on the ACV-1030 `B800h` framebuffer window and its
full-address port decode.

## Baseline Startup

1. Boot to a known text mode and run `ACVBoing.COM` with no command tail.
2. Confirm the display enters a stable 160x200 packed-nibble image: black
   background, blue/purple grid, and a red/white bouncing checker ball.
3. Confirm the image has no vertical displacement, rolling, or loss of color.
   This validates BIOS mode 4 followed by `67h=18h`, `65h=01h`, `80h` to
   `03DDh`, then hidden mode `4Ah` to `03D8h`.
4. Press `ESC`. Confirm the speaker is silent and the display returns to the
   BIOS video mode active before launch.

## CGA/TTL Output

1. Connect the CGA/TTL display and repeat the baseline startup test.
2. Toggle `SPACE` to hide/show the grid, `S` to toggle retrace synchronization,
   and `D` to toggle trails. Confirm controls preserve ball motion and exit.
3. Confirm the ball indexes render as fixed IRGB red and white and the grid as
   the fixed IRGB interpretation of index 1. Palette RAM writes must not be
   expected to alter this output.
4. Check ball edges at the left and right bounce limits and the bottom of the
   grid for corruption. This exercises both 0x0000 even and 0x2000 odd scanline
   banks in the `B800h` window.

## Composite Output

1. Connect the direct composite output and repeat baseline startup.
2. Confirm the NTSC image is stable and the ball/grid use the programmed
   palette values: black, blue/purple, red, and white.
3. Toggle each runtime control (`SPACE`, `S`, `D`) repeatedly while the ball
   crosses both screen boundaries. Confirm no palette corruption, blanking, or
   tearing beyond the intentional behavior of disabled vsync/trails.
4. Press `ESC`, then rerun the program. Confirm palette streaming closes with
   `80h` and neither launch leaves the display in a damaged state.

## Record

Record monitor type, ACV-1030 revision, CPU speed, exit-mode result, and any
composite-only color or timing differences. CGA/TTL is expected to remain fixed
IRGB; programmable palette differences are a composite-only result.