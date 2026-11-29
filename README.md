# Amiga Boing Ball Demo — CGA, Olivetti PC1 & ACV-1030

A recreation of the legendary **Amiga Boing Ball** demo (1984 Winter CES) in two versions:

- **CGA** — 320×200, 4 colors (Mode 4), requires an 80186-compatible CPU or newer
- **Olivetti PC1** — 160×200, 16 colors (hidden mode), uses the V6355D's extended palette
- **ACV-1030** — 160×200, 16-color hidden mode on a 12 MHz 286 with the ACV-1030 ISA card

By **Retro Erik** — [YouTube: Retro Hardware and Software](https://www.youtube.com/@RetroErik)

![IBM PC / Compatible](https://img.shields.io/badge/Platform-IBM%20PC%20%2F%20Compatible-blue)
![CGA](https://img.shields.io/badge/Platform-CGA-blue)
![Olivetti Prodest PC1](https://img.shields.io/badge/Platform-Olivetti%20Prodest%20PC1-blue)
![ACV-1030](https://img.shields.io/badge/Platform-ACV--1030-blue)
![License](https://img.shields.io/badge/License-CC%20BY--NC%204.0-green)

### 📥 [Download PC1BOING.COM — Olivetti PC1 version](PC1%20Boing/PC1BOING.COM)
### 📥 [Download ACVBoing.COM — ACV-1030 version](ACV%20Boing/bin/ACVBoing.COM)
### 📥 [Download CGABNG1.COM — CGA with live rendering](CGA%20Boing/bin/CGABNG1.COM)
### 📥 [Download CGABNG2.COM — CGA with cached rendering](CGA%20Boing/bin/CGABNG2.COM)

All four executables are also available under [GitHub Releases](https://github.com/RetroErik/Amiga-Boing-Ball-for-PC/releases/latest).

Written in 100% x86 assembly (NASM). The CGA builds run on compatible hardware and in DOSBox; the PC1 and ACV-1030 builds require their respective video hardware or a suitable emulator.

## What It Does

- **Sphere-mapped checkerboard ball** — real-time rotation with 22° tilt
- **Amiga-style grid room** — back wall with perspective floor
- **Smooth bounce** — half-sine arc (fast at ground, hangs at apex)
- **PC speaker boing** — a chirp on each wall and ground bounce
- **Wall bouncing** — ball reflects off left and right edges
- Press **ESC** to exit back to DOS

### PC1 Version — Extra Controls

`PC1BOING` uses cached sprites by default. Run `PC1BOING /R` to calculate the sphere in real time. Both modes use the same controls:

| Key | Function |
|-----|----------|
| ESC | Quit to DOS |
| SPACE | Toggle grid on/off |
| S | Toggle vsync on/off |
| D | Toggle ball trail on/off |

## Color Mapping

### CGA Version

CGA Mode 4, Palette 1 (high intensity):

| Element | Amiga Original | CGA |
|---------|---------------|-----|
| Ball "red" checkers | Red | Bright magenta |
| Ball "white" checkers | White | White |
| Grid lines | Purple | Bright cyan |
| Background | Light grey | Black |

### PC1 Version

Olivetti PC1 hidden mode (160×200, 4bpp, 16-color palette):

| Element | Amiga Original | PC1 |
|---------|---------------|-----|
| Ball "red" checkers | Red | Red (R=7, G=0, B=0) |
| Ball "white" checkers | White | White (R=7, G=7, B=7) |
| Grid lines | Purple | Purple (R=3, G=0, B=7) |
| Background | Light grey | Black |

### ACV-1030 Version

The ACV-1030 port retains the PC1 packed 160x200x16 framebuffer and CGA
interlace layout, but uses the documented `B800h` color/graphics window and
full DX-based `03D8h`, `03D9h`, `03DDh`, and `03DEh` access. It is verified on
a 12 MHz 286 with `67h=18h` and NTSC color timing (`65h=01h`).

| Output | Color behavior |
|---------|----------------|
| Composite | Uses the programmed palette: black background, blue/purple grid, red checks, and white checks. Verified working on hardware. |
| CGA/TTL | Uses fixed IRGB interpretations of the same color indexes. The composite palette does not affect this output, so colors are less faithful to the intended palette. |

## Building

### Requirements

- **NASM** — Netwide Assembler

### CGA Version

Build both versions from the same source, from this project directory:

```bash
mkdir "CGA Boing/bin"
nasm -f bin "CGA Boing/CGABoing.asm" -o "CGA Boing/bin/CGABNG1.COM" -l "CGA Boing/bin/CGABNG1.lst"
nasm -f bin -DCACHED_BALL=1 "CGA Boing/CGABoing.asm" -o "CGA Boing/bin/CGABNG2.COM" -l "CGA Boing/bin/CGABNG2.lst"
```

- **CGABNG1.COM:** original per-pixel sphere calculations, smaller screen updates, and non-blocking sound.
- **CGABNG2.COM:** same screen updates and sound, with the 16 checkerboard phases cached at startup. Uses about 27 KiB of extra RAM and takes longer to start, but removes sphere calculations during playback.

#### CGA speed comparison

Measured over 120 frame intervals after startup in DOSBox 0.74-3, with `machine=cga`, `core=normal`, `cycles=fixed 2400`, and vertical retrace sync enabled. These are emulator results, not PC1 hardware measurements.

| Build | FPS | vs. original | VRAM copied per frame (max) |
|---|---:|---:|---:|
| Original CGA (retired) | 6.62 | Historical baseline | 16,000 bytes |
| CGABNG1.COM | 6.66 | +0.6% | 1,886 bytes |
| CGABNG2.COM | 59.05 | 8.92× | 1,886 bytes |

Both new builds copy about **88% less** to VRAM. Version 1 still spends most of its time doing sphere math. Version 2 is **8.86× as fast as Version 1** at these settings and runs close to the emulated 60 Hz refresh rate. The animation advances once per frame, so the ball also moves faster.

### PC1 Version

```bash
nasm -f bin "PC1 Boing/PC1-Boing.asm" -o "PC1 Boing/PC1BOING.COM"
```

For patched 86Box with the standalone Yamaha V6355D card, run `PC1BOING /E` (cached) or `PC1BOING /E /R` (live). The `/E` switch selects `B800h` instead of the real PC1's `B000h`. Use the card's **True colour** setting; an unpatched 86Box build does not render this hidden mode. The PC1 build avoids the immediate `IMUL` form that can give incorrect results on 86Box's NEC V20.

#### PC1 speed comparison

Measured over 120 frame intervals with vsync on in patched 86Box 7.0 (Generic XT, NEC V20 at 10 MHz, Yamaha V6355D). Cache startup is excluded. The original renderer was adapted for 86Box's framebuffer and immediate-`IMUL` issue and given the same grid and floor geometry for comparison.

| Renderer | FPS |
|---|---:|
| Original PC1 baseline | 5.07 |
| Live (`/R`) | 6.09 |
| Cached (default) | 30.34 |

The cached renderer was **5.0× as fast as `/R`** and **6.0× as fast as the original baseline** in this VM. These are not measurements on a real PC1.

### ACV-1030 Version

```bash
nasm -f bin "ACV Boing/ACV-Boing.asm" -o "ACV Boing/bin/ACVBoing.COM" -l "ACV Boing/bin/ACVBoing.lst"
```

The port targets an Intel 80286 and needs an ACV-1030 card. See the focused
[hardware test plan](ACV%20Boing/ACV-Boing-HARDWARE-TEST-PLAN.md) for the
separate CGA/TTL and composite checks.

### Run in DOSBox

```
mount c /path/to/this/folder
c:
cd "CGA Boing"
cd bin
CGABNG1.COM
```

Run `CGABNG2.COM` for the cached renderer instead.

### Run on Real Hardware

Copy the .COM file to a DOS boot floppy or CF card. The CGA builds require an 80186-compatible CPU or newer and CGA-compatible video. The PC1 version requires an Olivetti Prodest PC1. `ACVBoing.COM` requires an ACV-1030 card and has been verified on a 12 MHz 286 through its composite output.

## How It Works

### Double Buffering

Three memory regions are used:

1. **Grid buffer** — Pre-rendered once at startup (the wall + floor grid)
2. **Back buffer** — Grid is copied in, then the ball is drawn on top. The new CGA builds restore only the rectangle covering the previous and current ball positions.
3. **VRAM** — The new CGA builds copy that same rectangle at the start of vertical retrace, typically transferring under 1,900 bytes per frame instead of 16,000.

The new CGA builds start the boing just after the floor or wall contact is drawn and advance the speaker sweep without pausing the animation. The original CGA build played its floor sound every 32 frames, even though the bounce cycle is 64 frames long. That triggered an extra boing at the top of the arc; there is no ceiling collision.

### Sphere Mapping

Each ball pixel goes through a real-time pipeline:

1. Look up circle width from `span_half` table (pre-computed √(R²−y²))
2. Rotate (ix, iy) by 22° using fixed-point cos/sin
3. Map rotated ry → latitude angle via `sphere_angle` table (arcsin lookup)
4. Normalize rx → longitude via reciprocal multiply (division-free)
5. Combine longitude + latitude + frame rotation → checker parity

### PC1 Optimizations

Both PC1 modes draw a wider grid with two additional vertical lines on each side. The ball bounces and plays a wall boing at the outer grid lines. They copy only the rectangle covering the current and previous ball positions, refreshing the full screen when needed, such as when the grid changes or the trail is cleared. Floor and wall boings start on the contact frame without blocking rendering.

The default mode caches all 16 rotation phases at both packed-pixel alignments at startup (about 26 KiB of extra RAM). The `/R` renderer instead uses these per-frame optimizations:

- **Incremental rotation** — Instead of 2× IMUL per pixel (~260 cycles each), the rotated coordinates are stepped with ADD/SUB per pixel (~8 cycles). Only 2 IMULs per row remain for initialization. This reduces ~6,400 IMULs/frame to ~80.
- **Compute-once / write-twice** — Checker colors are computed into a scanline buffer, then replayed to both screen rows (needed for aspect ratio correction: 160×200 pixels are 2× wider). Halves all remaining per-pixel work.
- **Register-based inner loops** (thanks to Jim Leonard) — Three hot-path changes that eliminate unnecessary memory round-trips:
  - `.compute_loop`: accumulator byte/mask moved from memory variables into DH/DL registers; buffer counter replaced with a running BX pointer
  - `.replay_loop`: VRAM offset maintained as a running BX pointer, buffer offset as running SI — eliminates per-iteration recomputation
  - `.get_checker_inc`: rotation span kept in DX register instead of writing to memory and reading it back

  These changes save ~110,000 cycles/frame (~14ms at 8MHz), resulting in a **2–3 FPS improvement** measured on real hardware.

### Memory Layout Differences

| | CGA (320×200) | PC1 (160×200) | ACV-1030 (160×200) |
|--|---------------|---------------|---------------------|
| Bits per pixel | 2 (4 pixels/byte) | 4 (2 pixels/byte) | 4 (2 pixels/byte) |
| VRAM segment | B800h | B000h | B800h |
| Even rows | +0000h | +0000h | +0000h |
| Odd rows | +2000h | +2000h | +2000h |
| Bytes/row | 80 | 80 | 80 |
| Ball radius | 40px | 20px (doubled vertically) | 20px (doubled vertically) |

### Lookup Tables

| Table | Size | Purpose |
|-------|------|---------|
| `bounce_table` | 128 bytes | Half-sine curve for vertical position |
| `sphere_angle` | 21–41 bytes | arcsin lookup for sphere mapping |
| `span_half` | 21–41 bytes | Circle half-widths (√(R²−y²)) |
| `recip_R` | 42–82 bytes | Reciprocal table to eliminate division |

## File Structure

```
Amiga Boing Demo/
├── README.md
├── .gitignore
├── CGA Boing/
│   ├── CGABoing.asm        CGA source (320×200, 4 colors)
│   ├── bin/CGABNG1.COM    CGA build with live rendering
│   ├── bin/CGABNG2.COM    CGA build with cached rendering
│   └── CGABoing.png        Screenshot
└── PC1 Boing/
    ├── PC1Boing.asm        PC1 source (160×200, 16 colors)
    ├── PC1BOING.COM        Pre-built PC1 binary
    └── PC1Boing.png        Screenshot
└── ACV Boing/
  ├── ACV-Boing.asm       ACV-1030 source (160×200, 16 colors)
  ├── bin/ACVBoing.COM    Pre-built ACV-1030 binary
  └── ACV-Boing-HARDWARE-TEST-PLAN.md
```

## Credits

Inspired by the original [Amiga Boing Ball demo](https://en.wikipedia.org/wiki/Boing_Ball) by Dale Luck and R.J. Mical (1984).

## License

This project is licensed under the **Creative Commons Attribution-NonCommercial 4.0 International License**. See the [LICENSE](LICENSE) file for details.

---

## YouTube

For more retro computing content, visit my YouTube channel **Retro Hardware and Software**:
[https://www.youtube.com/@RetroErik](https://www.youtube.com/@RetroErik)
