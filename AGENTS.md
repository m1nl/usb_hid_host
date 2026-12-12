# Project notes for future runs

## Verilog and SystemVerilog

- Use the `verilog-coding` and `verible-formatter` skills when creating or
  modifying Verilog or SystemVerilog files.
- Keep one ordinary module port per declaration with an explicit `wire` or
  `reg` type. Preserve port order, width, signedness, and driving semantics.
- Verible-managed files have the standalone marker `// @formatter: verible`
  within the last ten lines. Preserve existing markers and run the skill's
  formatter after editing managed files. Format unmarked files manually and
  get permission before adding a marker to an existing file.

## Current structure

- `dualport` is the current implementation. The previous core is on `main`.
  Check the branch before backporting changes or using old integration examples.
- `rtl/usb_hid_host.sv` is the public top. One instance serves both physical
  ports and shares one `ukp` sequencer, `hid` decoder, and microcode memory.
  The supplied RTL and firmware target `PORTS=2`.
- `rtl/ukp.sv` implements USB signaling, bit stuffing, speed detection, byte
  strobes, and instruction execution. `rom/ukp.s` handles enumeration, device
  classification, polling cadence, endpoint selection, and special requests.
  `rtl/hid.sv` captures descriptor bytes, packs selected report bytes, and
  decodes keyboard, mouse, and gamepad data. The public top latches the outputs.
- `FULL_SPEED=1` uses a 60 MHz clock and supports both device speeds.
  `FULL_SPEED=0` uses a 12 MHz clock for low speed. The production interval
  counter divides a millisecond by `PORTS`, so the two-port scheduler ticks
  every 0.5 ms.
- `examples/icepi-zero/` is the runnable ECP5 board example. Its PLL derives
  the 60 MHz USB clock from the board's 50 MHz input. `Xilinx/` contains the
  migrated two-port wrapper, a reset synchronizer, and board integration
  references.
- Older files such as a user-supplied `wow.v` may duplicate active module
  names. Compile the current split RTL for `dualport`.

## Microcode memory and runtime updates

- Edit `rom/ukp.s` and regenerate the images from the repository root with
  `(cd rom && python3 asukp.py)`. Keep `rom/ukp.lst` and
  `rom/usb_hid_host_rom.mem` in sync. The raw `rom/usb_hid_host_rom.bin`
  is generated locally.
- The memory has 2,048 byte-wide entries and 11-bit addresses. The current
  image uses 1,664 entries. The assembler aligns branch and call targets to
  eight-entry boundaries and does not enforce the memory capacity. Check the
  generated image and targets after microcode edits.
- `MEMORY_FILE` initializes both ROM variants. A relative path is resolved from
  the simulator or synthesis working directory. The IcePi Zero and cocotb
  directories have links to the repository image.
- `DUAL_ROM=0` selects `rtl/usb_hid_host_rom.v` and drives `rom_b_dout` to
  zero. `DUAL_ROM=1` selects `rtl/usb_hid_host_dual_rom.v`. Include the dual
  module in the source list for the writable configuration.
- In dual mode, port A fetches UKP instructions on `clk`. Port B is synchronous
  to `rom_b_clk`, which may share `clk` or use a separate clock. Use
  `rom_b_addr[10:0]`, `rom_b_en`, `rom_b_we`, and
  `rom_b_din[7:0]` for writes. An enabled read with `rom_b_we=0` updates
  `rom_b_dout[7:0]`. The output holds during writes and disabled cycles.
- Hold the host in reset during a patch, then read back the bytes before
  releasing reset. Writes survive host reset. FPGA reconfiguration reloads
  the boot image. A port A fetch concurrent with a same-address write has
  device-dependent data.
- Keeping reads and writes mutually exclusive on port B and using
  `no_rw_check` for cross-port collisions mapped the writable memory to one
  ECP5 `DP16KD` in synthesis. The read-during-write variants tried in that
  comparison consumed two blocks and additional logic.

## Report handling

- `typ` describes the report associated with `full_report`. Value 0 means no
  report type, 1 is keyboard, 2 is mouse, and 3 is gamepad. Sample `report_port` and
  `typ` on the same strobe. The last report type can remain after a disconnect.
  Use `port_connected[p]` for enumeration status. It reflects `connected[p]`
  with `connerr[p]` excluded.
- Keyboard and mouse outputs are shared. The top tracks the last owning port
  independently for each type and emits zeroed release reports when that port
  goes down. Composite releases have an idle clock between them. The six
  keyboard slots are `key_0` through `key_5`. Mouse deltas are signed and
  should be consumed once per mouse report.
- Gamepad directions and buttons are indexed by port and latch independently.
  Extra buttons for port `p` occupy `game_extra[4*p +: 4]`.
- VID and PID are saved per port. Microcode addresses 0–3 access their
  little-endian bytes. Address 4 is a temporary descriptor byte, and
  `LOAD 5` reads the current port's type. The classifier reuses address 4
  for the interface class, subclass, and protocol.
- `SAVE 5` writes the active port's gamepad profile from W. `SAVE 6` and
  `SAVE 7` write the low and high bytes of the port's report mask from W.
  `LOAD 6` and `LOAD 7` read the mask bytes. The Arduino classifier and
  `configure_gamepad` choose these values in microcode.
- Enumeration depends on the all-ones report mask and buffer wraparound.
  During polling, select masks using the sequencer's `typ_next` for the
  active port. Using the decoded `typ` there previously corrupted the first
  report's layout.
- The decoder has eight storage bytes and interrupt reads can receive up to
  16 payload bytes. `report_mask` selects original byte offsets, `rcvct`
  tracks those offsets, and `dat_idx` packs selected bytes. `crc_tail` rolls
  back the storage index at packet completion. Short packets can strobe CRC
  bytes, while the receive limit can suppress them. Check the first report,
  short packets, full-length packets, and packet boundaries when editing
  masks or counters. A count of 16 strobes alone cannot distinguish 16 payload
  bytes from 14 payload bytes plus CRC.
- The UKP sampling block discards a stuffed bit when `nrzrxct == 6`. Preserve
  the same guard on the byte strobe:
  `if (ukprdy && nrzrxct != 6 && bitaddr[2:0] == 3'b000)`. Without it, stuffing
  at a byte boundary duplicated the preceding byte. The user confirmed the
  fix on hardware for spurious 8BitDo Pro 3 directions during small horizontal
  stick movements. Focused Icarus tests reproduced the duplicate at both speeds
  by forcing the receive sample and NRZI path.
- The X-Input mask `16'h02bd` packs original offsets 0, 2, 3, 4, 5, 7, and 9.
  The high bytes of the left-stick X and Y axes are `dat[5]` and `dat[6]`.

### Device profiles

- Conventional boot combos use keyboard interface 0 on endpoint 1 and mouse
  interface 1 on endpoint 2. A failed mouse setup falls back to keyboard-only
  polling. The mouse status path accepts an empty DATA0 or DATA1 packet and
  retries NAK with a bounded count. It rejects an ACK-only or nonempty DATA
  status reply.
- Preserve the dedicated Pi-top keyboard/trackpad (`1c40:04d4`) and TMK ADB
  converter (`feed:0adb`) paths when changing generic combo polling. Pi-top
  includes a dummy media-key endpoint read. TMK uses a dedicated mouse mask.
  Logitech Unifying and TMK were hardware-tested as keyboard and mouse combos
  on `dualport`.
- The Arduino/SparkFun profile now lives in microcode. The CDC IAD tuple
  `02/00/00` and VID `2341` or `1b4f` select internal type 5 for any PID.
  The Caterina bootloader's `02/02/01` layout is excluded. The profile uses
  IN endpoint 4 and mask `16'h01fe`, which skips report ID 2 and keeps the
  standard eight-byte keyboard payload. `KEYBOARD_SUPPORT` gates decoding,
  and the old `FORCE_ARDUINO_KEYBOARD` parameter belonged to the previous core.
- The Arduino profile assumes standard AVR CDC + Keyboard layout with
  Keyboard as the sole HID producer. Arduino Keyboard 1.0.7 and the user's
  NicoHood HID-Project 2.8.4 `Keyboard` API use the expected report ID and
  payload. The HID-Project `BootKeyboard` API has no report ID. NKRO and
  CDC-disabled or rearranged layouts require different handling.
- For the 8BitDo Micro in D-Input mode (`2dc8:9020`), mask `16'h0302` packs
  original bytes 1, 8, and 9 into `dat[0:2]`. `dat[0][3]` disables directions
  when set. Bits 2:0 encode the circular hat starting at up. A/B/X/Y use
  `dat[1]` bits 0/1/3/4. Select/Start use `dat[2]` bits 2/3.
  Extra buttons `{L2, L, R2, R}` are
  `{dat[2][0], dat[1][6], dat[2][1], dat[1][7]}`. The mapping was checked
  against the earlier `wow.v` implementation.

## Control-transfer invariants

- Capture descriptor fields before `status_read00`, since later traffic can
  overwrite the shared report buffer. A control read finishes with OUT to the
  current device address, a zero-payload DATA1 with CRC16 bytes `00 00`, and
  a device handshake. `status_read00` and `status_read10` retry NAK and use
  the combined STALL/timeout failure path.
- During enumeration, `frame` waits one 0.5 ms slot for each port, including
  an empty peer. Each active port receives a SOF or keep-alive every 1 ms.
  The labels before SYNC align the four OUTB instructions with the following
  EOP. UKP clears the bit timing and prescaler in WAIT to align port slots.
- After the SET_ADDRESS status ACK, `address_recovery` calls `frame` twice.
  The following SET_CONFIGURATION setup calls it once more. Six slot
  boundaries leave at least 2.5 ms even if the first slot is partial.
  The production-timer bench measured 2.504–3.009 ms across both speeds
  and both mixed-speed arrangements.
- UKP has a two-entry return stack. Use tail jumps to avoid a third nested
  CALL. Keep outgoing bytes contiguous, including the EOP timing. The shared
  `status_zlp` path tail-jumps to `rcvdt` after EOP/HIZ.
- The optional HID report-descriptor read requests nine bytes and discards
  their contents. Successful reads use OUT status. A STALL can skip the
  optional request. The core decodes fixed layouts and profiles.
- Preserve the user's area priority. Receive CRC validation is deliberately
  omitted, and the user accepted one STALL/timeout flag when both failures
  lead to the same recovery. General data-toggle duplicate suppression,
  generic short-packet termination, and X-Input vendor-read OUT status have
  been identified as remaining protocol work. SOF uses a constant frame
  number. Several SETUP and SET_ADDRESS handshake paths still have limited
  error handling.
- Relevant USB 2.0 sections include 8.5.3 for control transfers, 8.6 for data
  toggles, 9.2.6.2–3 for reset and address recovery, and 7.1.18.1 for packet
  timing.

## Xilinx integration

- `Xilinx/usb_hid_host_dual.v` now instantiates one shared host with both USB
  lanes. It uses the internal single-port ROM and preserves the existing
  application ports. Do not restore the old two-host arrangement or its
  external ROM, `cs`, `busy`, and `dbg_hid_regs` connections.
- Keyboard and optional mouse reports cross from `usb_clk` to `clk` as
  complete records through one XPM asynchronous FIFO. Output strobes have
  an idle cycle between events. Keep the existing initial clear report and
  the four public keyboard slots in this wrapper. Gamepad state crosses
  independently per port through `xpm_cdc_array_single`, and connection
  errors use `xpm_cdc_pulse`.
- `DEBUG=1` selects physical port 0, `DEBUG=2` selects port 1, and `DEBUG=0`
  disables output. `DEBUG_MODE=0` captures raw HID data for reports from
  the selected connected port. Mode 1 logs connection status changes and
  mode 2 logs USB line transitions. The README gives the current bit layout.
- `Xilinx/system_top.v` is an IOBUF snippet for a board top.
  `Xilinx/system_constr.xdc` is board-specific.
  `Xilinx/usb_hid_host_dual.xdc` references the wrapper's
  `util_reset_sync_0` instance. Compile the wrapper and reset synchronizer
  alongside the split core in Vivado with XPM support.
- The wrapper passed Verilog-2005 syntax and Icarus elaboration against the
  current core with missing XPM modules skipped. Earlier behavior checks used
  temporary synthetic XPM models. Vivado synthesis and board testing for the
  migrated wrapper remain unverified.

## Verification

Run the checks relevant to the request and respect task-specific limits on
simulation or hardware access. The following commands are available from the
repository root.

```sh
verilator --lint-only -Wno-fatal --top-module usb_hid_host \
  rtl/usb_hid_host.sv rtl/ukp.sv rtl/hid.sv \
  rtl/usb_hid_host_rom.v rtl/usb_hid_host_dual_rom.v
verilator --lint-only -Wno-fatal --top-module usb_hid_host -GFULL_SPEED=0 \
  rtl/usb_hid_host.sv rtl/ukp.sv rtl/hid.sv \
  rtl/usb_hid_host_rom.v rtl/usb_hid_host_dual_rom.v
git diff --check
```

- `python3 tb/test_control_read_status.py` regenerates the ROM in a temporary
  directory, compares generated files, checks capacity, and runs standalone
  Icarus tests. OUT status at addresses 0 and 1 covers ACK, NAK retry, STALL,
  and receive timeout at both speeds. The status bench accelerates frame
  timing. The separate address recovery bench uses the production timer.
  The writable ROM bench patches a program above address `0x3ff`, reads it
  back, and checks that UKP executes it after reset.
- `python3 tb/test_arduino_keyboard.py` injects AVR descriptor and report
  bytes at the UKP/HID interface. It runs the actual classifier and endpoint
  routines, covering both VIDs, multiple PIDs, Caterina rejection, ordinary
  boot keyboard controls, report decoding, and disabled keyboard support.
- `python3 tb/test_port_metadata.py` checks connection bits, report source
  ports, independent gamepad state, keyboard and mouse releases, and default
  and alternate `MEMORY_FILE` paths.
- `python3 tb/test_ukp_tx.py` checks generated assets, token CRC5, SET_PROTOCOL
  CRC16, enumeration and boot-combo fallback, reset recovery, and composite
  release events. It uses Icarus and runs the transmit scenarios at both
  speeds.
- `make -C tb` with Verilator and the dependencies in `tb/requirements.txt`
  drives a synthetic full-speed keyboard over D+/D−. The first interrupt
  report must set `typ == 1` and decode Left Shift plus A. The `VERILATOR`
  define shortens the frame timer and disables receive timeout, so that
  bench does not verify production timing. See `tb/README.md`.

## ECP5 build and area work

- The user's target is ECP5 and the area priority is minimum packed LUT usage.
  For area exploration, track timing separately and remeasure on the actual
  board top. The IcePi Zero example targets ECP5-25K/CABGA256. Its LED demo
  leaves some core outputs unused, which affects the synthesis result.
- Use `make -C examples/icepi-zero build` for a build without programming.
  Bare `make` and `debug` load the board, and `install` writes flash.
  The generated `synth.log` and `pnr.log` are ignored in that example.
- Use temporary mirrors for comparisons to preserve working sources and
  bitstreams. Area experiments may use nextpnr's `--timing-allow-fail`.
  `.SECONDARY:` in a temporary Makefile preserves the JSON/config
  intermediates. The current IcePi Zero recipe uses `synth_ecp5 -abc9`.
- Packed nextpnr `TRELLIS_COMB` sites include carry-chain and constant cells.
  Treat historical counts below as measurements of the old design and flags,
  without applying them directly to the shared two-port core.

### Historical measurements from the previous core

Using Yosys 0.68 and nextpnr-ecp5 0.10 on the board example at baseline
`41275e6`, the default recipe used 978 packed sites. The combination of
`-nowidelut -noccu2`, shared PC arithmetic, and parallel register loads used
694 sites and 332 FFs, down from 335 FFs, with one EBR and one PLL. With
those flags, the baseline and shared-PC-only variants used 779 and 725 sites
respectively. The combined design passed all 755 matched equivalence points
for `FULL_SPEED=1` and built through ecppack. Recheck the new mapping before
using these changes as area recommendations. Artifacts were under
`/tmp/usb_hid_lut_review/`.

The older Arduino VID profile was measured under `-abc9`. The original
profile comparison was 812 to 831 packed sites and 347 to 348 FFs. Alternative
case selectors cost 884 and 866 sites versus 831. Registering IN, OUT, or
both payloads cost 882, 850, or 895 sites versus 831. A registered
descriptor-guard predicate reduced a different guarded variant from 861 to
823 sites with one more FF. The current microcode owns classification and
endpoint choice, so these numbers apply to the previous RTL.
Artifacts included `/tmp/promicro_vid_profile/`,
`/tmp/usb_payload_register_review/`, `/tmp/arduino_descriptor_guard/`, and
`/tmp/arduino_keyboard_register/`.

## Historical protocol investigations

- The October 2026 TMK review used a descriptor dump and a local LUFA tree
  when available. LUFA revision `d6a7df4f78898957fa6d5b63e62015ce763560d4`
  waited for OUT status after descriptor reads. A mock-endpoint reproduction
  showed that a new SETUP could abort the stream and then be lost when the
  old request returned to the control handler. Completing OUT status avoided
  that reproducer. These older mock tests preceded the current reported TMK
  combo hardware test.
- The previous ROM refactor fit its original 1,024-nibble limit at exactly
  1,024 nibbles. That capacity and the three-boundary SET_ADDRESS wait
  belonged to the one-port implementation. Temporary artifacts were under
  `/tmp/tmk_hid_review/` and `/tmp/ukp_rom_refactor/`. Earlier receive-to-ACK
  measurements of about 4.7 full-speed and 4.3 low-speed bit times covered
  selected pre-refactor paths only.
- The focused bit-stuffing reproducer and older board build artifacts were
  under `/tmp/usb_stuff_boundary/`. Temporary directories may disappear.
  Source and tracked tests are the persistent reference.
