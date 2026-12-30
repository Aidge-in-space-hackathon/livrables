# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project

Aidge 2026 challenge deliverable (Viveris / CNES): on-board neural image compression for a lunar rover, running on a PYNQ-Z2 (2× Cortex-A9 + Zynq-7020 FPGA). The model is Ballé 2018 factorized prior (N=128, M=192) quantized to 8-bit integers. Only the encoder runs on the board; decoding is done on the ground in floating-point PyTorch.

Comments, identifiers, script output and docs are in **French**; keep it that way.

## Commands

On Windows there is no local `make`, cross-compiler, qemu or verilator: run everything through Docker (from PowerShell, at the repo root).

```sh
docker build -t aidge-livrable .
docker run --rm -v "${PWD}:/app" aidge-livrable make             # build/encodeur_fpga, build/encodeur_cpu
docker run --rm -v "${PWD}:/app" aidge-livrable make test        # no board: runs both encoders under qemu, cmp with exemples/reference_*.ais
docker run --rm -v "${PWD}:/app" aidge-livrable make simulation  # Verilator, must print "TOUT EXACT" twice
docker run --rm -v "${PWD}:/app" aidge-livrable make poids       # re-exports weights (downloads Kodak), must equal modele/*.bin
docker run --rm -it -v "${PWD}:/app" aidge-livrable sh bench.sh viveris-test root@<board-ip>
```

Inside the container:

- Single encoder test (after `make build/encodeur_fpga_emul`; the last three arguments are cores, images per batch, batches in flight):
  `qemu-arm-static build/encodeur_fpga_emul modele/params_fpga.bin modele/tables.bin exemples/images.bin build/test.ais 2 8 1 && cmp build/test.ais exemples/reference_fpga.ais`
- Single simulation run (after `make simulation` has built `obj/`): `cd fpga/simulation && python3 essai.py <latency> <stall %> [seed]`
- Full bench without a board: `sh bench.sh exemples emulateur` (needs `make test` first; exact output, meaningless timings)
- `bench.sh` environment variables: `SANS_CPU=1` (FPGA only), `DIVISEUR=13` (FPGA at 76.9 MHz), `CLE=<ssh key>`

There is no linter. `make bitstream FPGA=<tools dir>` needs an openXC7 toolchain that is not in the Docker image (see `fpga/README.md`).

## The central invariant: bit-exact output

Every check is a byte-for-byte comparison of `.ais` files, not a quality tolerance. Splitting images into different batch sizes must not change the output. The FPGA and CPU encoders legitimately produce *different* files (integer GDN sums vs float GDN), so each has its own reference.

A deliberate change to the numerics, weights or stream format means regenerating `modele/params_*.bin` and `tables.bin`, `exemples/reference_*.ais`, and the SHA-256 hashes in `outils/attendus.json` (which `bilan.py` uses to print VÉRIFIÉ / DIFFÉRENT; its Viveris hashes require running on all of `viveris-test/`).

## Architecture

Pipeline: `outils/images.py` (images → raw 64×64 RGB tiles, `images.bin`) → C encoder → `.ais` stream → `outils/bilan.py` (decodes, computes PSNR/bpp, writes `resultats/<date>/`). `bench.sh` orchestrates this from the PC; it runs `outils/carte.sh` on the board, which loads the bitstream, sets the FPGA clock and feeds the watchdog.

**FPGA encoder (`src/encodeur_fpga.c`)**: the FPGA computes only integer sums (the 4 convolutions and the 3 GDN weighted sums); the ARM cores do everything else (scaling, y², division/square root, entropy coding). Each batch moves through 15 states: even states are CPU steps, picked up tile by tile by the `ouvrier` threads; odd states are FPGA steps, run for the whole batch by the `pilote` thread. Several batches are in flight, most advanced first. Memory is shared through the cache-coherent ACP port, using physically contiguous blocks found via `/proc/self/pagemap` and mapped through `/dev/mem`.

**`src/encodeur_cpu.c`** is the FPGA-less speed reference: the same network with float GDN. Both encoders include `src/codage.h`, the arithmetic coder.

**Contracts duplicated across languages.** Changing one side requires changing the others:

| Contract | Places |
| :- | :- |
| Engine behaviour | `fpga/moteur.v`; `emule()` in `encodeur_fpga.c` (the `-DEMUL` model `make test` uses); expected values in `fpga/simulation/essai.py` |
| Register map (0x43C00000) | `fpga/registres.v`; `cmd()` in `encodeur_fpga.c`; `cmd()` in `essai.py` |
| Weight packing: 256-byte lines, two weights per DSP, second weight decremented when the first is negative | `lignes()` in `outils/exporter.py`; `emule()`; `poids()` in `essai.py`; `moteur.v` |
| `params.bin` / `tables.bin` layout | `outils/exporter.py`; the readers in `encodeur_fpga.c`, `encodeur_cpu.c` and `codage.h` |
| Quantized arithmetic and rounding | `Quant` / `QuantFPGA` in `outils/modele.py`; the C encoders |
| Arithmetic coder | `src/codage.h`; `outils/aidge_in_space/entropy.py` |

`make test` never exercises the Verilog, and `make simulation` never exercises the C: an engine change needs both, plus a new bitstream and a run on the real board.

`outils/aidge_in_space/` is vendored unchanged from the team's AIDGE-IN-SPACE repository; don't edit it here.

## FPGA pitfalls

- Never clock the FPGA above 100 MHz: nextpnr reports 117 MHz, but results are wrong at 111 MHz on the board. The setting in use is 90.9 MHz (`DIVISEUR=11`).
- Editing the Verilog, even just a comment, changes placement (line numbers end up in yosys net names). Any new `fpga.bin` must be validated on the board with `bench.sh`.

## Repository notes

- Shell, C, Python, Verilog and Makefile sources must keep LF line endings (`.gitattributes`): they run in Docker and on the board.
- `viveris-test/` holds the 1,248 test images supplied by Viveris. They belong to a third party: don't copy them elsewhere.
