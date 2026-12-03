#!/usr/bin/env python3
"""
Terrain generator -- bit-accurate software model of the FPGA design.

Same inputs and outputs as the DE25-Standard design:

    INPUTS                                  OUTPUTS
    ------                                  -------
    reset_n    board reset, active low      pixel stream  640 x 480, 24-bit RGB
    sw[9:0]    base seed                                  (what hdmi_tx_d carries:
    KEY0       generate new terrain,                       R = 23:16, G = 15:8, B = 7:0)
               active low
    (clock)    a free-running 24-bit        hex5..hex0    the 24-bit mixed seed,
               counter, captured at                       6 hex digits, 7-seg
               the moment KEY0 is pressed                 active low "gfedcba"

SEED = seed_mix(SW, counter at the press).  Every press gives a new terrain,
even with the same switches.  After reset the counter is taken as 0, so the
power-up map depends on the switches alone.  The number on HEX5..HEX0 is the
whole seed: `--seed 0xD94901` redraws exactly the map the board is showing.

Pure standard library -- no numpy, no PIL -- so it runs on any Python 3.8+.

------------------------------------------------------------------------------
ARCHITECTURE -- one function / class below per block in the diagram
------------------------------------------------------------------------------

  SW ----+    +-------------------- Terrain Generation Engine (50 MHz) -----------------+
         v    |                       +------+                                          |
  +-------+   |  +----------+  +----+ | RAM1 |  9 x  9  +---------+  +--------+  +-----+ |
  | Input |---+->|  PRNG    |->|Grid|-| RAM2 | 17 x 17->|Bilinear |->| Octave |->| HM  | |
  | Ctrl  |   |  |xorshift32|  |Init| | RAM3 | 33 x 33  | Interp  |  |Combiner|  |BRAM | |
  +-------+   |  +----------+  |FSM | +------+          |  (x3)   |  +--------+  |64x64| |
  KEY0 --^    |                +----+                   +---------+              +--+--+ |
              +-----------------------------------------------------------------------|---+
                                                                                       |
              +------------------ HDMI Rendering Engine (pixel clock) ---------------v---+
              |   +-------------+     +-------------+     +------------------+          |
              |   | Coordinate  | --> |   Color     | --> | HDMI Controller  | --> monitor
              |   |   Mapper    |     |   Mapper    |     |      (IP)        |          |
              |   +-------------+     +-------------+     +------------------+          |
              +-------------------------------------------------------------------------+

  input_controller   InputController  sync KEY0, falling-edge detect, capture SW and
                                      the free-running counter; seed = seed_mix(...)
                                      (xor, rotate, negate, xorshift -- all bijective)
  PRNG               Xorshift32       32-bit xorshift (13, 17, 5), loaded with the
                                      24-bit seed, warmed up WARMUP steps before use
  Grid Init FSM      grid_init_fsm    fills RAM1, RAM2, RAM3 in that order, row
                                      major, one PRNG step per byte (top 8 bits)
  RAM1/2/3           lists            9x9 (81 B), 17x17 (289 B), 33x33 (1,089 B)
  Bilinear Interp    bilinear_interp  each grid stretched onto 64 x 64.  Grid
                                      spacing is 64/(N-1) = 8, 4, 2 heightmap
                                      cells -- powers of two, so it is shifts only
  Octave Combiner    octave_combiner  weighted sum (weights add to 256, so >> 8)
                                      plus a contrast stretch back to full range
  Heightmap BRAM     list[4096]       64 x 64 x 8 bit (4,096 B), written at
                                      50 MHz, read at the pixel clock (dual clock)
  Coordinate Mapper  coordinate_mapper  screen (x, y) -> heightmap (hx, hy).
                                      640/64 = 10 and 480/64 = 7.5, done as a
                                      constant multiply and shift -- no divider
  Color Mapper       color_mapper     height -> biome color, lerped inside a band
  HDMI Controller    (provided hdmi.vhd)  640x480 @ 60 Hz raster

TIMING NOTE
  A new terrain is 32 warm-up + 1,459 grid bytes + 4,096 heightmap writes,
  about 5,600 clocks = 112 us at 50 MHz.  Vertical blanking is 45 lines =
  1.4 ms, so starting the generator at frame_sync finishes well inside the
  blanking interval: the screen never shows a half-written heightmap.  That
  is why the model updates the image on whole-frame boundaries only.

ARITHMETIC
  Everything is integer: 32-bit wrap-around shifts, signed products followed
  by an arithmetic shift right.  Python's >> on negative ints floors exactly
  like numeric_std.shift_right on signed, so the files this writes are golden
  vectors for each block's VHDL testbench (see --dump-dir).

------------------------------------------------------------------------------
USAGE
------------------------------------------------------------------------------
    python terrain_model.py --sw 0x2A5
        power-up map for SW = 0x2A5 (counter 0) -> terrain_0.bmp

    python terrain_model.py --seed 0xD94901
        redraw the map whose seed the board shows on HEX5..HEX0

    python terrain_model.py --sw 5 --press 5 5 300:123456
        reset with SW = 5, then press KEY0 three times: SW 5, SW 5 again,
        SW 300 with the counter at 123456.  A press without ":COUNTER" uses
        a random counter value, like a human would.  Every press makes a
        new map: terrain_0.bmp .. terrain_3.bmp.

    python terrain_model.py --sw 0x2A5 --dump-dir vectors
        also write ram1/ram2/ram3/heightmap/pixels .hex (one value per line,
        row major) and heightmap.bmp (64 x 64 greyscale) for the last terrain.
"""

import argparse
import os
import random
import struct
import sys

# =============================================================================
# CONFIGURATION -- the VHDL package constants
# =============================================================================
IMG_W = 640                 # same as every other lab: 640 x 480 @ 60 Hz
IMG_H = 480
SW_BITS = 10                # SW[9:0]
SEED_BITS = 24              # mixed seed: exactly HEX5..HEX0
SEED_MASK = (1 << SEED_BITS) - 1

HM_SIZE = 64                # Heightmap BRAM is HM_SIZE x HM_SIZE x 8 bit
HM_BITS = 6                 # log2(HM_SIZE)

GRID_SIZES = (9, 17, 33)    # RAM1, RAM2, RAM3: (N-1) must divide 64
OCTAVE_WEIGHTS = (160, 64, 32)   # coarse to fine, sum = 256 -> ">> 8"
assert sum(OCTAVE_WEIGHTS) == 256

MASK32 = 0xFFFFFFFF
PRNG_SEED_MIX = 0x9E3779B9  # XORed with SW so the state is never zero
WARMUP = 32                 # PRNG steps discarded after seeding

# Octave combiner contrast stretch about mid-grey: h' = 128 + (h-128)*NUM >> 2.
# Averaging three interpolated random grids bunches heights near 128; this
# spreads them back out so every biome shows up.
STRETCH_NUM = 7             # x1.75

# Coordinate mapper constants: floor(x / 10) == (x * 205) >> 11 for x < 640,
# floor(y * 64 / 480) == (y * 8739) >> 16 for y < 480.  Checked at import.
CM_X_MUL, CM_X_SHIFT = 205, 11
CM_Y_MUL, CM_Y_SHIFT = 8739, 16

# Color mapper biome bands on the 8-bit height:
#            start   color at start       color at top of band
BANDS = (
    (0,   (8,   24,  80),  (20,  60, 140)),   # deep water
    (96,  (20,  60, 140),  (50, 120, 190)),   # shallow water
    (118, (200, 190, 130), (225, 215, 160)),  # beach
    (128, (80, 150,  60),  (50, 120,  40)),   # grassland
    (165, (40, 100,  35),  (30,  75,  30)),   # forest
    (195, (110,  95,  80), (140, 130, 120)),  # rock
    (225, (225, 225, 230), (255, 255, 255)),  # snow
)


def lerp8(a, b, t):
    """a + (b - a) * t / 256.  Signed product, arithmetic shift right."""
    return a + (((b - a) * t) >> 8)


def clamp8(v):
    return 0 if v < 0 else 255 if v > 255 else v


# =============================================================================
# BLOCK: Input Controller
# =============================================================================
def rotl24(x, k):
    return ((x << k) | (x >> (SEED_BITS - k))) & SEED_MASK


def seed_mix(sw, counter):
    """Switches + captured counter -> 24-bit seed.  Same as terrain_pkg.
    Every step is a bijection, so for fixed switches each counter value
    gives its own seed."""
    s = ((sw << (SEED_BITS - SW_BITS)) | sw) & SEED_MASK  # SW in 23:14 and 9:0
    x = (counter & SEED_MASK) ^ s
    x = rotl24(x, 7)                                      # rotate
    x = (-x) & SEED_MASK                                  # negate
    x ^= x >> 11                                          # xorshift
    return x


class InputController:
    """Falling-edge detect on KEY0.  Every press captures the switches and
    the free-running counter and generates a new terrain.  Reset generates
    from the switches with the counter taken as 0."""

    def __init__(self):
        self.seed = 0
        self.key_prev = 1

    def step(self, sw, key0_n, reset_n=1, counter=0):
        sw &= (1 << SW_BITS) - 1
        if not reset_n:
            self.seed = seed_mix(sw, 0)
            self.key_prev = 1
            return True                        # reset always generates
        pressed = self.key_prev == 1 and key0_n == 0
        self.key_prev = key0_n
        if pressed:
            self.seed = seed_mix(sw, counter)
            return True
        return False


# =============================================================================
# BLOCK: PRNG (xorshift32)
# =============================================================================
class Xorshift32:
    def __init__(self, seed):
        self.state = (seed ^ PRNG_SEED_MIX) & MASK32
        assert self.state != 0
        for _ in range(WARMUP):
            self.next()

    def next(self):
        x = self.state
        x ^= (x << 13) & MASK32
        x ^= x >> 17
        x ^= (x << 5) & MASK32
        self.state = x
        return x

    def next_byte(self):
        return self.next() >> 24               # top 8 bits


# =============================================================================
# BLOCK: Grid Init FSM -> RAM1, RAM2, RAM3
# =============================================================================
def grid_init_fsm(seed):
    """Returns [ram1, ram2, ram3], each a flat row-major list of bytes."""
    prng = Xorshift32(seed)
    return [[prng.next_byte() for _ in range(n * n)] for n in GRID_SIZES]


# =============================================================================
# BLOCK: Bilinear Interpolation (one instance per grid RAM)
# =============================================================================
def bilinear_interp(ram, n, hx, hy):
    """Value of an n x n grid at heightmap cell (hx, hy), 0..255."""
    step_bits = HM_BITS - (n - 1).bit_length() + 1      # log2(64 / (n-1))
    assert (n - 1) << step_bits == HM_SIZE
    gx, gy = hx >> step_bits, hy >> step_bits
    frac_mask = (1 << step_bits) - 1
    tx = (hx & frac_mask) << (8 - step_bits)            # 8-bit fraction
    ty = (hy & frac_mask) << (8 - step_bits)
    i = gy * n + gx
    top = lerp8(ram[i],     ram[i + 1],     tx)
    bot = lerp8(ram[i + n], ram[i + n + 1], tx)
    return lerp8(top, bot, ty)


# =============================================================================
# BLOCK: Octave Combiner -> Heightmap BRAM
# =============================================================================
def octave_combiner(o1, o2, o3):
    acc = o1 * OCTAVE_WEIGHTS[0] + o2 * OCTAVE_WEIGHTS[1] + o3 * OCTAVE_WEIGHTS[2]
    h = acc >> 8
    return clamp8(128 + (((h - 128) * STRETCH_NUM) >> 2))


def generate_heightmap(rams):
    """Walks the 64 x 64 heightmap address in row-major order, as the engine
    does, and returns the BRAM contents (address = hy * 64 + hx)."""
    hm = []
    for hy in range(HM_SIZE):
        for hx in range(HM_SIZE):
            octs = [bilinear_interp(r, n, hx, hy) for r, n in zip(rams, GRID_SIZES)]
            hm.append(octave_combiner(*octs))
    return hm


# =============================================================================
# BLOCK: Coordinate Mapper
# =============================================================================
def coordinate_mapper(x, y):
    hx = (x * CM_X_MUL) >> CM_X_SHIFT
    hy = (y * CM_Y_MUL) >> CM_Y_SHIFT
    return (hy << HM_BITS) | hx                # heightmap BRAM read address


assert all(((x * CM_X_MUL) >> CM_X_SHIFT) == x * HM_SIZE // IMG_W for x in range(IMG_W))
assert all(((y * CM_Y_MUL) >> CM_Y_SHIFT) == y * HM_SIZE // IMG_H for y in range(IMG_H))


# =============================================================================
# BLOCK: Color Mapper
#   Band select is a priority compare; in-band position is
#   (h - start) * INV >> 8 with INV a per-band constant -- no divider.
# =============================================================================
_BAND_TABLE = []
for _i, (_start, _lo, _hi) in enumerate(BANDS):
    _end = BANDS[_i + 1][0] if _i + 1 < len(BANDS) else 256
    _BAND_TABLE.append((_start, 65536 // (_end - _start), _lo, _hi))


def color_mapper(h):
    for start, inv, c_lo, c_hi in reversed(_BAND_TABLE):
        if h >= start:
            break
    t = min(255, ((h - start) * inv) >> 8)
    r = lerp8(c_lo[0], c_hi[0], t)
    g = lerp8(c_lo[1], c_hi[1], t)
    b = lerp8(c_lo[2], c_hi[2], t)
    return (r << 16) | (g << 8) | b


# Color mapper is a function of 8 bits only -- a 256-entry ROM in hardware.
COLOR_ROM = tuple(color_mapper(h) for h in range(256))


# =============================================================================
# HDMI Rendering Engine -- one frame in raster (pixel_req) order
# =============================================================================
def render_frame(heightmap):
    return [COLOR_ROM[heightmap[coordinate_mapper(x, y)]]
            for y in range(IMG_H) for x in range(IMG_W)]


# =============================================================================
# Top level, stepped one video frame at a time
# =============================================================================
SEVEN_SEG = (  # "gfedcba", active low -- same table as digit_display.vhd
    0b1000000, 0b1111001, 0b0100100, 0b0110000, 0b0011001, 0b0010010,
    0b0000010, 0b1111000, 0b0000000, 0b0010000, 0b0001000, 0b0000011,
    0b1000110, 0b0100001, 0b0000110, 0b0001110,
)


class TerrainSystem:
    """The inputs are only acted on at frame_sync, so a per-frame model is
    exact as far as what reaches the screen."""

    def __init__(self):
        self.input_ctrl = InputController()
        self.rams = None
        self.heightmap = [0] * (HM_SIZE * HM_SIZE)
        self.frame = None

    @property
    def seed(self):
        return self.input_ctrl.seed

    def step(self, sw, key0_n=1, reset_n=1, counter=0):
        """Advance one frame.  Returns (pixels, hex_codes, generated), with
        hex_codes = [hex5, ..., hex0]."""
        generated = self.input_ctrl.step(sw, key0_n, reset_n, counter)
        if generated:
            self.render(self.seed)
        return self.frame, self.hex_codes(), generated

    def render(self, seed):
        self.rams = grid_init_fsm(seed)
        self.heightmap = generate_heightmap(self.rams)
        self.frame = render_frame(self.heightmap)

    def hex_codes(self):
        s = self.seed
        return [SEVEN_SEG[(s >> (4 * d)) & 0xF] for d in range(5, -1, -1)]


# =============================================================================
# Output files
# =============================================================================
def write_bmp(path, pixels, width=IMG_W, height=IMG_H):
    """24-bit uncompressed BMP, bottom-up, B G R -- same as the lab testbenches."""
    pad = (4 - (width * 3) % 4) % 4
    image_size = (width * 3 + pad) * height
    with open(path, "wb") as f:
        f.write(b"BM")
        f.write(struct.pack("<IHHI", 54 + image_size, 0, 0, 54))
        f.write(struct.pack("<IiiHHIIiiII", 40, width, height, 1, 24, 0,
                            image_size, 2835, 2835, 0, 0))
        for y in range(height - 1, -1, -1):
            row = bytearray()
            for p in pixels[y * width:(y + 1) * width]:
                row += bytes((p & 0xFF, (p >> 8) & 0xFF, (p >> 16) & 0xFF))
            f.write(row + b"\x00" * pad)


def write_hex(path, values, digits):
    with open(path, "w") as f:
        for v in values:
            f.write("%0*X\n" % (digits, v))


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
def parse_sw(s):
    v = int(s, 0)
    if not 0 <= v < (1 << SW_BITS):
        hint = ""
        if 0 <= v <= SEED_MASK:
            hint = ("; if %s is the number on HEX5..HEX0, that is the seed: "
                    "use --seed %s" % (s, s))
        raise argparse.ArgumentTypeError(
            "switch value %s out of range 0..%d%s" % (s, (1 << SW_BITS) - 1, hint))
    return v


def parse_seed(s):
    v = int(s, 0)
    if not 0 <= v <= SEED_MASK:
        raise argparse.ArgumentTypeError(
            "seed %s out of range 0..0x%06X" % (s, SEED_MASK))
    return v


def parse_press(s):
    """'SW' or 'SW:COUNTER'.  Without a counter, pick one at random --
    that is what a human pressing the key effectively does."""
    sw_text, _, ctr_text = s.partition(":")
    sw = parse_sw(sw_text)
    if ctr_text:
        ctr = int(ctr_text, 0) & SEED_MASK
    else:
        ctr = random.randrange(1 << SEED_BITS)
    return sw, ctr


def main(argv=None):
    ap = argparse.ArgumentParser(
        description="Bit-accurate model of the FPGA terrain generator.")
    ap.add_argument("--sw", type=parse_sw, default=0,
                    help="switch value at reset (0..1023, hex ok: 0x2A5)")
    ap.add_argument("--press", type=parse_press, nargs="*", default=[],
                    metavar="SW[:COUNTER]",
                    help="press KEY0 once per value, with SW set to it and the "
                         "free-running counter at COUNTER (random if omitted)")
    ap.add_argument("--seed", type=parse_seed,
                    help="draw this 24-bit seed directly, as read off HEX5..HEX0 "
                         "(ignores --sw and --press)")
    ap.add_argument("--prefix", default="terrain",
                    help="output BMP prefix (default: terrain -> terrain_N.bmp)")
    ap.add_argument("--dump-dir", metavar="DIR",
                    help="write RAM, heightmap and pixel golden vectors here")
    args = ap.parse_args(argv)
    if os.path.dirname(args.prefix):
        os.makedirs(os.path.dirname(args.prefix), exist_ok=True)

    system = TerrainSystem()
    images = 0

    def report(label, result):
        nonlocal images
        pixels, codes, generated = result
        line = "%-28s seed=0x%06X  HEX5..0=%s" % (
            label, system.seed, " ".join(format(c, "07b") for c in codes))
        if generated:
            name = "%s_%d.bmp" % (args.prefix, images)
            write_bmp(name, pixels)
            images += 1
            print(line + "  -> " + name)
        else:
            print(line + "  (no press, screen not updated)")

    if args.seed is not None:
        system.input_ctrl.seed = args.seed
        system.render(args.seed)
        report("seed 0x%06X" % args.seed, (system.frame, system.hex_codes(), True))
    else:
        report("reset, sw=0x%03X" % args.sw,
               system.step(args.sw, key0_n=1, reset_n=0))
        for sw, ctr in args.press:
            system.step(sw, key0_n=1)                            # key up
            report("press, sw=0x%03X ctr=%d" % (sw, ctr),
                   system.step(sw, key0_n=0, counter=ctr))
            system.step(sw, key0_n=1)                            # release

    if args.dump_dir:
        dump_vectors(args.dump_dir, system)
    return 0


if __name__ == "__main__":
    sys.exit(main())
