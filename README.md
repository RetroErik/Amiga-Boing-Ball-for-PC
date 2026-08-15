# Amiga Boing Ball Demo — CGA, Olivetti PC1 & ACV-1030

A recreation of the legendary **Amiga Boing Ball** demo (1984 Winter CES) in two versions:

- **CGA** — 320×200, 4 colors (Mode 4), runs on any CGA-compatible PC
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
### 📥 [Download CGABOING.COM — CGA version](CGA%20Boing/CGABOING.COM)

Written in 100% x86 assembly (NASM). Both run as DOS .COM executables on real hardware and in DOSBox.

## What It Does

- **Sphere-mapped checkerboard ball** — real-time rotation with 22° tilt
- **Amiga-style grid room** — back wall with perspective floor
- **Smooth bounce** — half-sine arc (fast at ground, hangs at apex)
- **PC speaker boing** — rising-pitch chirp on each wall and ground bounce
- **Wall bouncing** — ball reflects off left and right edges
- Press **ESC** to exit back to DOS

### PC1 Version — Extra Controls

| Key | Function |
|-----|----------|
| ESC | Quit to DOS |
| SPACE | Toggle grid on/off |
| S | Toggle vsync on/off |
| D | Toggle ball trail on/off |

Note: The toggles don't noticeably change speed. The bottleneck is the per-pixel sphere mapping math, not the RAM copies.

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

```bash
nasm -f bin "CGA Boing/CGABoing.asm" -o "CGA Boing/CGABOING.COM"
```

### PC1 Version

```bash
nasm -f bin "PC1 Boing/PC1Boing.asm" -o "PC1 Boing/PC1BOING.COM"
```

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
CGABOING.COM
```

### Run on Real Hardware

Copy the .COM file to a DOS boot floppy or CF card. The CGA version runs on any CGA-compatible PC. The PC1 version requires an Olivetti Prodest PC1. `ACVBoing.COM` requires an ACV-1030 card and has been verified on a 12 MHz 286 through its composite output.

## How It Works

### Double Buffering

Three memory regions are used:

1. **Grid buffer** — Pre-rendered once at startup (the wall + floor grid)
2. **Back buffer** — Rebuilt each frame: grid is copied in, then the ball is drawn on top
3. **VRAM** — Back buffer is blitted here after vsync for tear-free display

### Sphere Mapping

Each ball pixel goes through a real-time pipeline:

1. Look up circle width from `span_half` table (pre-computed √(R²−y²))
2. Rotate (ix, iy) by 22° using fixed-point cos/sin
3. Map rotated ry → latitude angle via `sphere_angle` table (arcsin lookup)
4. Normalize rx → longitude via reciprocal multiply (division-free)
5. Combine longitude + latitude + frame rotation → checker parity

### PC1 Optimizations

The PC1 version includes several key optimizations:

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
│   ├── CGABOING.COM        Pre-built CGA binary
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
