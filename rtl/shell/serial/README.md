# MiSTer serial bridge RTL (MIT)

Core side of the serial bridge between a MiSTer core's serial lines and
vt-netd on the HPS. Layout and protocol: S8000_MiSTer `docs/serial-bridge.md`
(64 KB at DDRAM byte 0x30500000; header words 0-15, port descriptors at word
0x20 + 0x10·p, rings of S bytes per direction at byte 0x1000 + 2·S·p).
Core-agnostic: copy this directory into another core unchanged.

| file | role |
|---|---|
| `mstr_serial_ring.sv` | ring engine: one DDRAM client, N byte-stream ports |
| `mstr_pin_uart.sv` | UART on a serial chip's pins, between the chip and one engine port |

Benches: `tb/serial` (`make -C tb/serial`): the engine against a DDR3 model
with a scripted vt-netd (layouts N×S = 4×4K, 24×1K, 30×1K, 15×2K, 7×4K,
1×1K, 2×2K) and the pin UART (rates, framings, bit clock, autobaud, breaks,
overrun).

## mstr_serial_ring

```
mstr_serial_ring #(
  N = 4,                  // ports 1..30; 0x1000 + 2*S*N <= 0x10000
  SZ = 2,                 // S = 1 KB << SZ (word 6 bits 9:8)
  FD = 8,                 // FIFO bytes per port and direction
  PASS_CLKS = 21667,      // clocks between passes (<= 1 ms)
  REFRESH = 400,          // passes between rewrites of words 6, 7, 0 (<= 250 ms)
  TAG = 32'h5643_4544,    // word 0 core tag, byte 0 first ("DECV")
  BASE = 29'h060A_0000    // DDRAM word address of the window
) (
  clk, rst_n,             // rst_n: power-up
  hold,                   // core in reset: idle; a new epoch when it falls
  present, epoch,         // present: word 5 = {'VTND', epoch}; OSD mask = !present
  model[63:0],            // word 1, TTYPE answer, ASCII byte 0 first
  nports[4:0],            // word 0 N (<= N); ports >= nports are off
  // per port p (vectors, port p at [k*p +: k]):
  dtr, rts,               // +4 bits 0, 1
  tx_brk,                 // pulse: +1 on +4 break count
  mode[4*N],              // +6: [2:0] 0 off 1 dial-out 2 answer 3 raw, [3] raw TCP listen
  rate[32*N],             // +7 bits 31:0 (bit/s, 0 unknown)
  framing[8*N],           // +7 bits 39:32: {stop[1:0], parity[1:0], data bits[3:0]}
  geom[32*N],             // +8 {rows, columns} for NAWS (0 = 24 / 80)
  label[64*N],            // +9 ASCII, pty/log name
  tx_valid, tx_data[8*N], tx_ready,   // bytes to vt-netd
  tx_space,               // >= 2 FIFO entries free (CTS for a producer that cannot stall)
  rx_valid, rx_data[8*N], rx_ready,   // bytes from vt-netd
  rx_brk,                 // pulse per step of vt-netd's break count (+5 bits 15:8)
  dcd, ri, cts, dsr,      // +5 bits 0..3, low while the port is not live
  state[8*N],             // +10 bits 7:0
  listen_port[16*N],      // +11 bits 15:0
  ddr_busy, ddr_burstcnt, ddr_addr, ddr_dout, ddr_dout_ready,
  ddr_rd, ddr_din, ddr_be, ddr_we     // MiSTer DDRAM_* (64-bit words), one command at a time
);
```

Behaviour:
- Start (power-up and each fall of `hold`): reads word 0, epoch = old + 1
  (skipping 0); writes every descriptor's +0, +3, +4, +6..+9, then words
  1-4, 6, 7, then word 0 (epoch, N, tag).
- A pass every `PASS_CLKS`: word 5 read (`present`); every `REFRESH` passes
  words 6, 7, 0; per port each of +4, +6..+9 whose value differs from the
  last one written (a 150-bit shadow per port in MLAB), so a change lands
  in the next pass; all five on the first pass of an epoch and every
  `REFRESH` passes; for live ports a burst read of +0..+11, TX
  FIFO bytes into the ring (whole or partial words with byte enables), +0,
  RX ring bytes into the RX FIFO, +3.
- A port is live while `present`, not `hold`, p < `nports` and mode != 0.
  While not live its FIFOs are flushed, `tx_ready` is high (bytes dropped)
  and the modem outputs are 0.
- Throughput: up to `FD` bytes per pass per direction and port (32 KB/s at
  FD = 8 and 250 us).
- Commands are single words (writes) or one burst of 12 (descriptor read),
  issued in order, so data lands before the counter that publishes it.
- RX pacing is the consumer's job (a byte per character time).
- Breaks: the core's count goes to +4 bits 15:8; vt-netd's count steps
  pulse `rx_brk` (the consumer makes the ~250 ms condition).

Cost: no M10K, no DSP. FIFOs are 8x8 arrays (MLAB requested); per port about
50 flops of state plus the FIFOs; about 600 flops shared. Estimated 600-700
ALMs for N = 3 (the size of the engine it replaced in DEC_VT).

## mstr_pin_uart

For a core whose serial chip model is sealed: sits on the chip's pins and
gives one engine port. All pins synchronous to `clk`.

```
mstr_pin_uart #(
  BRK_CLKS = 21666667     // RxD break length (250 ms at 86.67 MHz)
) (
  input  clk, rst_n,
  input  [1:0]  rsrc,     // 0 bclk (x16 bit clock), 1 div, 2 autobaud (div until locked)
  input         bclk,     // line's x16 bit clock: one tick per rising edge
  input  [15:0] div,      // tick every div + 1 clocks (clk / (16 * baud) - 1)
  input  [7:0]  fmt,      // {stop[1:0] (1, 2, 3 = 1.5), parity[1:0] (0 none, 1 odd, 2 even,
                          //  3 mark/space: mark sent, not checked), data bits[3:0] (5..8)}
  output        ab_lock,  // autobaud measured a bit (shortest TxD low pulse >= 32 clocks)
  output [15:0] ab_div,   // its divider
  input         txd,      // chip TxD
  output        rxd,      // chip RxD
  input         dtr_n, rts_n,           // from the chip
  output        dcd_n, cts_n, dsr_n, ri_n,  // to the chip; cts_n = !(cts && tx_space)
  output        tx_valid, output [7:0] tx_data, input tx_ready,   // to engine tx_*
  output        tx_brk,   // pulse: break on TxD (zero data, low stop bit)
  output        tx_ovr,   // pulse: a byte dropped (previous one still held)
  input         tx_space, // engine tx_space
  input         rx_valid, input [7:0] rx_data, output rx_ready,   // from engine rx_*
  input         rx_brk,   // engine rx_brk: RxD low for BRK_CLKS after the current frame
  output        dtr, rts, // to engine dtr, rts
  input         dcd, cts, dsr, ri       // from engine
);
```

Wiring to the engine, port p: `tx_* -> tx_*[p]`, `rx_* <- rx_*[p]`,
`tx_brk -> tx_brk[p]`, `rx_brk <- rx_brk[p]`, `tx_space <- tx_space[p]`,
`dtr/rts -> dtr/rts[p]`, `dcd/cts/dsr/ri <- [p]`; `fmt` also feeds
`framing[p]`. RxD frames go out one per accepted byte at the tick rate, so
RX pacing is the line rate. A x16 bit clock works before any byte is sent;
autobaud needs the guest to send first. Cost: about 120 flops, no RAM or DSP.

## Status (2026-12-01)

- Done: engine and pin UART; DEC_VT on the engine (N = 3, S = 4 KB, tag
  `DECV`, labels `comm1..3`, Network lines Dial-out/Raw greyed via
  status_menumask[1] while vt-netd is absent); `make lint`, `make lint-emu`
  clean; `make -C tb/serial` ring (7 layouts) and uart PASS.
- Descriptor words +4, +6..+9 are written on change (was +4 and one of
  +6..+9 every pass, 2N writes per pass, 48 at N = 24): idle passes write
  none, the first pass of an epoch and every `REFRESH`-th pass write all
  5N. tb_ring checks this count over 43 idle passes and that a DTR,
  framing and mode change is in DDR after one pass; ring (7 layouts),
  uart, tb/crt arb PASS; lint, lint-emu clean.
- Not verified: tb/core `+port0=net +crtload` with the new vtpeer host
  model (run started, result not recorded here); the rest of `make tb`
  (unchanged blocks, tb/crt arb unchanged) not re-run; no Quartus fit.
- Open vs the note: ring data moves in single words, not bursts of 8.
