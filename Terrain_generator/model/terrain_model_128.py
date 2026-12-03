#!/usr/bin/env python3
"""
Terrain generator, 128 x 128 version -- bit-accurate model of a proposed
upgrade to the FPGA design.

Same board inputs and outputs as terrain_model.py (SW[9:0], KEY0, reset,
the clock-mixed 24-bit seed on HEX5..HEX0, 640 x 480 24-bit RGB), and the
same seed logic, PRNG and colour table -- those are imported from
terrain_model.py, so the two can never drift apart.  What changes:

                         64 x 64 (current VHDL)      128 x 128 (this model)
    heightmap            64 x 64 = 4 KB              128 x 128 = 16 KB
    grid RAMs            9, 17, 33                   9, 17, 33, 65  (+4,225 B)
    octave weights       160, 64, 32                 144, 64, 32, 16
    screen px per cell   10 x 7.5                    5 x 3.75
    display mapping      nearest cell (blocky)       bilinear between cells
                                                     (--nearest to compare)

WHY BOTH CHANGES
    A bigger heightmap alone only gives smoother blobs: the finest grid
    sets the smallest feature.  The 4th grid (65 x 65, spacing 2 cells =
    10 screen pixels) adds the fine detail; the bilinear display mapping
    removes the block edges.

HOW THE VHDL (Terrain_generator_2/vhdl) DOES IT -- this script is its spec
    * Grid spacing on the heightmap: 128/8, 128/16, 128/32, 128/64 =
      16, 8, 4, 2 cells -- shifts and masks only, as before.
    * Generation at 50 MHz: each grid RAM is stored twice, so a column's top
      and bottom corner are read together -- 2 clocks per cell, 32,768
      clocks + 5,718 for the grid fill = 0.77 ms, inside the 1.44 ms
      vertical blank, so the no-tearing, no-double-buffer scheme still works.
    * Display: each screen pixel needs 4 heightmap cells.  The heightmap is
      split into 4 banks by (row parity, column parity), so those 4 cells
      are always in different banks and are read in ONE clock.  The
      smoothed pixel takes 6 clocks to compute, more than hdmi allows, so
      a run-ahead renderer keeps up to 4 pixels computed ahead of the raster
      in a small FIFO (primed in vertical blank, after the engine is done).
    * The right / bottom neighbour on the last column / row: this model
      clamps it; the VHDL zeroes its weight instead.  Same result.
    * Coordinate mapper, fixed point 8.8, constant multiply + shift:
          U = (x * 52429) >> 10     = x * 128/640 * 256   (hx = U >> 8)
          V = (y * 69906) >> 10     = y * 128/480 * 256   (hy = V >> 8)
      Both constants are rounded UP from the exact 52428.8 and 69905.07:
      rounding down makes floor() fall one cell short wherever the exact
      position is a whole number (every 5th column, every 15th row).  The
      import-time asserts check every pixel.
      The fraction (low 8 bits) is the bilinear weight.  The right and
      bottom neighbours are clamped to cell 127 at the screen edge.
    * Block RAM: 16 KB + 5.6 KB of grids, about 2% of the Agilex 5.

USAGE (same options as terrain_model.py, plus two)
    python terrain_model_128.py --sw 0x2A5
    python terrain_model_128.py --seed 0xD94901
    python terrain_model_128.py --sw 5 --press 5 300:123456
    python terrain_model_128.py --sw 0x2A5 --nearest      blocky, to compare
    python terrain_model_128.py --sw 0x2A5 --compare      also draw the same
                                                          seed with the 64x64
                                                          design, side by side
    python terrain_model_128.py --sw 0x2A5 --dump-dir vectors
"""

import argparse
import os
import sys

import terrain_model as base
from terrain_model import (IMG_W, IMG_H, SW_BITS, SEED_BITS, SEED_MASK,
                           Xorshift32, InputController, COLOR_ROM, SEVEN_SEG,
                           lerp8, clamp8, write_bmp, write_hex,
                           parse_sw, parse_seed, parse_press)

# =============================================================================
# CONFIGURATION
# =============================================================================
HM_BITS = 7
HM_SIZE = 1 << HM_BITS                    # 128
HM_MAX = HM_SIZE - 1

GRID_SIZES = (9, 17, 33, 65)              # (N-1) divides 128 -> power-of-two spacing
OCTAVE_WEIGHTS = (144, 64, 32, 16)        # coarse to fine, sum = 256 -> ">> 8"
assert sum(OCTAVE_WEIGHTS) == 256

STRETCH_NUM = 7                           # contrast x1.75, as in the 64x64 design

# Coordinate mapper, 8.8 fixed point (see docstring).
CM_X_MUL, CM_Y_MUL, CM_SHIFT = 52429, 69906, 10   # both rounded UP: see docstring


# =============================================================================
# Grid Init FSM -> RAM1..RAM4
# =============================================================================
def grid_init_fsm(seed):
    prng = Xorshift32(seed)
    return [[prng.next_byte() for _ in range(n * n)] for n in GRID_SIZES]


# =============================================================================
# Bilinear Interpolation (x4) -- grids onto the 128 x 128 heightmap
# =============================================================================
def bilinear_interp(ram, n, hx, hy):
    step_bits = HM_BITS - ((n - 1).bit_length() - 1)     # log2(128 / (n-1))
    assert (n - 1) << step_bits == HM_SIZE
    gx, gy = hx >> step_bits, hy >> step_bits
    mask = (1 << step_bits) - 1
    # 8-bit fraction.  Spacing 16 needs a 4-bit fraction widened by << 4;
    # all spacings here are <= 256, so the shift is never negative.
    tx = (hx & mask) << (8 - step_bits)
    ty = (hy & mask) << (8 - step_bits)
    i = gy * n + gx
    top = lerp8(ram[i],     ram[i + 1],     tx)
    bot = lerp8(ram[i + n], ram[i + n + 1], tx)
    return lerp8(top, bot, ty)


# =============================================================================
# Octave Combiner -> Heightmap BRAM (128 x 128)
# =============================================================================
def octave_combiner(octaves):
    acc = sum(o * w for o, w in zip(octaves, OCTAVE_WEIGHTS))
    h = acc >> 8
    return clamp8(128 + (((h - 128) * STRETCH_NUM) >> 2))


def generate_heightmap(rams):
    hm = []
    for hy in range(HM_SIZE):
        for hx in range(HM_SIZE):
            hm.append(octave_combiner(
                [bilinear_interp(r, n, hx, hy) for r, n in zip(rams, GRID_SIZES)]))
    return hm


# =============================================================================
# Coordinate Mapper + display interpolation + Color Mapper
# =============================================================================
def coordinate_mapper(x, y):
    """Screen pixel -> heightmap position in 8.8 fixed point."""
    return (x * CM_X_MUL) >> CM_SHIFT, (y * CM_Y_MUL) >> CM_SHIFT


# The fixed-point mapping must agree with the exact one on the cell index.
assert all(((x * CM_X_MUL) >> CM_SHIFT) >> 8 == x * HM_SIZE // IMG_W for x in range(IMG_W))
assert all(((y * CM_Y_MUL) >> CM_SHIFT) >> 8 == y * HM_SIZE // IMG_H for y in range(IMG_H))


def render_frame(hm, smooth=True):
    # Per-column and per-row mapping, computed once (the hardware does this
    # with a counter and a constant multiply).
    cols = []
    for x in range(IMG_W):
        u, _ = coordinate_mapper(x, 0)
        hx = u >> 8
        cols.append((hx, min(hx + 1, HM_MAX), u & 0xFF))
    pixels = []
    for y in range(IMG_H):
        _, v = coordinate_mapper(0, y)
        hy = v >> 8
        ty = v & 0xFF
        row0 = hy * HM_SIZE
        row1 = min(hy + 1, HM_MAX) * HM_SIZE
        for hx0, hx1, tx in cols:
            if smooth:
                top = lerp8(hm[row0 + hx0], hm[row0 + hx1], tx)
                bot = lerp8(hm[row1 + hx0], hm[row1 + hx1], tx)
                h = lerp8(top, bot, ty)
            else:
                h = hm[row0 + hx0]
            pixels.append(COLOR_ROM[h])
    return pixels


# =============================================================================
# Top level
# =============================================================================
class TerrainSystem128:
    def __init__(self, smooth=True):
        self.smooth = smooth
        self.input_ctrl = InputController()
        self.rams = None
        self.heightmap = [0] * (HM_SIZE * HM_SIZE)
        self.frame = None

    @property
    def seed(self):
        return self.input_ctrl.seed

    def step(self, sw, key0_n=1, reset_n=1, counter=0):
        generated = self.input_ctrl.step(sw, key0_n, reset_n, counter)
        if generated:
            self.render(self.seed)
        return self.frame, self.hex_codes(), generated

    def render(self, seed):
        self.rams = grid_init_fsm(seed)
        self.heightmap = generate_heightmap(self.rams)
        self.frame = render_frame(self.heightmap, self.smooth)

    def hex_codes(self):
        s = self.seed
        return [SEVEN_SEG[(s >> (4 * d)) & 0xF] for d in range(5, -1, -1)]


def side_by_side(left, right):
    """Two 640 x 480 frames -> one 1280 x 480 frame."""
    out = []
    for y in range(IMG_H):
        out.extend(left[y * IMG_W:(y + 1) * IMG_W])
        out.extend(right[y * IMG_W:(y + 1) * IMG_W])
    return out


def dump_vectors(directory, system):
    os.makedirs(directory, exist_ok=True)
    for i, ram in enumerate(system.rams, 1):
        write_hex(os.path.join(directory, "ram%d.hex" % i), ram, 2)
    write_hex(os.path.join(directory, "heightmap.hex"), system.heightmap, 2)
    write_hex(os.path.join(directory, "pixels.hex"), system.frame, 6)
    grey = [(h << 16) | (h << 8) | h for h in system.heightmap]
    write_bmp(os.path.join(directory, "heightmap.bmp"), grey, HM_SIZE, HM_SIZE)
    print("golden vectors written to " + directory)


# =============================================================================
# Command line
# =============================================================================
def main(argv=None):
    ap = argparse.ArgumentParser(
        description="128 x 128 terrain generator model (4 octaves, smooth display).")
    ap.add_argument("--sw", type=parse_sw, default=0,
                    help="switch value at reset (0..1023, hex ok: 0x2A5)")
    ap.add_argument("--press", type=parse_press, nargs="*", default=[],
                    metavar="SW[:COUNTER]",
                    help="press KEY0 once per value (COUNTER random if omitted)")
    ap.add_argument("--seed", type=parse_seed,
                    help="draw this 24-bit seed directly (as shown on HEX5..HEX0)")
    ap.add_argument("--nearest", action="store_true",
                    help="nearest-cell display mapping (blocky) instead of bilinear")
    ap.add_argument("--compare", action="store_true",
                    help="put the 64x64 design's image of the same seed on the left")
    ap.add_argument("--prefix", default="terrain128",
                    help="output BMP prefix (default: terrain128 -> terrain128_N.bmp)")
    ap.add_argument("--dump-dir", metavar="DIR",
                    help="write RAM, heightmap and pixel vectors for the last terrain")
    args = ap.parse_args(argv)
    if os.path.dirname(args.prefix):
        os.makedirs(os.path.dirname(args.prefix), exist_ok=True)

    system = TerrainSystem128(smooth=not args.nearest)
    images = 0

    def report(label, result):
        nonlocal images
        pixels, codes, generated = result
        line = "%-28s seed=0x%06X  HEX5..0=%s" % (
            label, system.seed, " ".join(format(c, "07b") for c in codes))
        if not generated:
            print(line + "  (no press, screen not updated)")
            return
        name = "%s_%d.bmp" % (args.prefix, images)
        if args.compare:
            old = base.TerrainSystem()
            old.render(system.seed)
            write_bmp(name, side_by_side(old.frame, pixels), 2 * IMG_W, IMG_H)
            line += "  (left: 64x64, right: 128x128)"
        else:
            write_bmp(name, pixels)
        images += 1
        print(line + "  -> " + name)

    if args.seed is not None:
        system.input_ctrl.seed = args.seed
        system.render(args.seed)
        report("seed 0x%06X" % args.seed, (system.frame, system.hex_codes(), True))
    else:
        report("reset, sw=0x%03X" % args.sw,
               system.step(args.sw, key0_n=1, reset_n=0))
        for sw, ctr in args.press:
            system.step(sw, key0_n=1)
            report("press, sw=0x%03X ctr=%d" % (sw, ctr),
                   system.step(sw, key0_n=0, counter=ctr))
            system.step(sw, key0_n=1)

    if args.dump_dir:
        dump_vectors(args.dump_dir, system)
    return 0


if __name__ == "__main__":
    sys.exit(main())
