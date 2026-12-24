# usb_hid_host

A compact FPGA USB host core for low-speed and full-speed keyboards, mice, and gamepads.

**The new default branch is [`dualport`](https://github.com/m1nl/usb_hid_host/tree/dualport). The previous version is available on [`main`](https://github.com/m1nl/usb_hid_host/tree/main).**

```sh
git clone --branch dualport https://github.com/m1nl/usb_hid_host.git
```

## Design overview

One `usb_hid_host` instance services two physical USB ports. Both ports share a UKP microcode sequencer, a synchronous instruction ROM, and one HID decoder. The sequencer selects a port for each transaction and keeps per-port working state, including connection, speed, and device type. Device VID/PID and gamepad state are also kept per port. Sharing the sequencer and decoder reduces the hardware needed for two ports.

UKP handles signaling, serialization, bit stuffing, and reception on D+/D−. The microcode controls enumeration, device classification, endpoint selection, polling intervals, and device-specific initialization. The HID decoder selects the relevant bytes from each report, packs them into an eight-byte buffer, and maps those bytes to the public outputs. Interrupt reads can receive up to 16 payload bytes, so profiles can select fields beyond the first eight.

The core runs entirely in FPGA logic. Full-speed mode uses a 60 MHz clock and can also service low-speed devices. Low-speed-only mode uses a 12 MHz clock. The supplied microcode and RTL target two ports.

## Integration

Compile these four sources and instantiate `usb_hid_host` with named port connections.

- [`rtl/usb_hid_host.sv`](rtl/usb_hid_host.sv)
- [`rtl/ukp.sv`](rtl/ukp.sv)
- [`rtl/hid.sv`](rtl/hid.sv)
- [`rtl/usb_hid_host_rom.v`](rtl/usb_hid_host_rom.v)

The top-level module instantiates its own ROM. Make the generated image available to synthesis and simulation under the path selected by `MEMORY_FILE`. Relative paths are resolved from the tools' working directory. Projects migrating from `main` should update their source list, USB wiring, and report handling for the interfaces below. [ROM image](rom/usb_hid_host_rom.mem)

| Parameter | Default | Purpose |
| --- | --- | --- |
| `PORTS` | `2` | Number of physical port lanes. Use `2` with the supplied implementation. |
| `FULL_SPEED` | `1` | `1` uses a 60 MHz clock with full- and low-speed device support. `0` uses a 12 MHz clock for low speed. |
| `KEYBOARD_SUPPORT` | `1` | Enable keyboard decoding. |
| `MOUSE_SUPPORT` | `1` | Enable mouse decoding. |
| `GAME_SUPPORT` | `1` | Enable gamepad decoding. |
| `SWAP_AB_XY` | `0` | Set to `1` to swap A/B and X/Y for all gamepad profiles on both ports. |
| `MEMORY_FILE` | `"usb_hid_host_rom.mem"` | Initialization file for the internal microcode ROM. |
| `DUAL_ROM` | `0` | Set to `1` for the writable dual-port microcode memory described below. |

Drive `reset` high to reset the core. For each physical port, connect the D+ and D− pin levels to `usb_dp_i[p]` and `usb_dm_i[p]`. Drive those pins from `usb_dp_o[p]` and `usb_dm_o[p]` while `usb_oe[p]` is high, and put the outputs in high impedance otherwise. The IcePi Zero example shows the top-level bidirectional connections. [Example RTL](examples/icepi-zero/top.sv)

### Interpreting reports

| Signal | Meaning |
| --- | --- |
| `full_report` | One-clock pulse for a decoded input report or a keyboard or mouse release event generated on disconnect. |
| `report_port` | Physical port index associated with the event. Sample it with `full_report`. |
| `typ` | Report type. `0` means no type, `1` keyboard, `2` mouse, and `3` gamepad. Sample it with `full_report`. |
| `port_connected[p]` | Port `p` has completed enumeration and is free of a reported connection error. |
| `connerr[p]` | Connection or protocol error indication for port `p`. |
| `dbg_hid_report` | Shared packed receive buffer for debugging. |

#### Keyboard

`key_modifiers` holds the modifier bitmap. `key_0` through `key_5` hold up to six HID usage codes, with zero used for empty slots. The keyboard outputs are shared across ports and hold the most recent keyboard state. To retain a separate keyboard state for each port, latch the outputs by `report_port` on keyboard events. [Keyboard usage code reference](https://gist.github.com/MightyPork/6da26e382a7ad91b5496ee55fdc73db2)

#### Mouse

`mouse_btn[2:0]` holds middle, right, and left button state. `mouse_dx` and `mouse_dy` are signed eight-bit relative movements. Consume each movement once on a mouse event and use `report_port` to route it to the correct port. A disconnect release clears the shared mouse state when the departing port owns it.

#### Gamepad

Directions and primary buttons are bit vectors indexed by port. For example, `game_l[1]` is the left direction on port 1. `game_extra[4*p +: 4]` holds the four profile-specific extra buttons for port `p`. Gamepad state is held independently for each port and cleared when that port goes down.

## Device support

| Device or profile | Behavior |
| --- | --- |
| Boot keyboards and mice | Fixed keyboard and mouse report layouts. |
| Boot keyboard and mouse composites | Supports keyboard interface 0 on IN endpoint 1 and mouse interface 1 on IN endpoint 2. A failed mouse setup leaves keyboard polling active. |
| Pi-top keyboard/trackpad (`1c40:04d4`) | Device-specific keyboard and trackpad polling, with a read of the media-key endpoint to keep reports flowing. |
| TMK ADB converter (`feed:0adb`) | Device-specific keyboard and mouse polling and report handling. |
| Arduino and SparkFun AVR keyboards | The microcode recognizes VIDs `2341` and `1b4f` with the standard CDC association layout (`02/00/00`), across PIDs. It uses IN endpoint 4 and expects report ID 2 followed by the eight-byte keyboard payload. The standard Caterina layout (`02/02/01`) is excluded. |
| Gamepads | Xbox 360-compatible initialization and device-specific 8BitDo mappings, including the Micro in D-Input mode (`2dc8:9020`). |
| Switch Pro ID (`057e:2009`) | Skips the HID report descriptor, sends `80 04` once on OUT endpoint 2, then polls IN endpoint 1. Decodes report `0x30` using the 8BitDo M30 2.4G layout. Other controllers sharing the ID may need additional initialization. |
| SpeedLink Competition Pro Extra | PC (`0738:2217`) uses bytes 0/1/2 for buttons/X/Y. Android (`0079:181c`) uses bytes 0/3/4 and maps button bits 3/0/4/1 to A/B/X/Y. PS3 mode is unsupported. |
| Generic joysticks | For 3–4 byte reports, use X/Y in bytes 0/1 and A/B/X/Y in byte 2 bits 0–3 (legacy Competition Pro and simple DB9 adapters). Other lengths retain the SNES-style mapping, which needs bytes 3/4 for axes and 5/6 for buttons. |
| THEC64 (`1c59:0023`, `1c59:0024`) | Same button and length rules as generic joysticks, with X/Y always in bytes 0/1. This also handles the three-byte adapter. The long-report layout is provisional. |

The AVR keyboard profile assumes CDC is enabled, the HID interface uses endpoint 4, and Keyboard is the sole HID report producer. Other interface orders, report IDs, and NKRO layouts can require another profile.

Generic and THEC64 long reports map A/B/X/Y to byte 5 bits 6/5/7/4 (zero-based). For reports of at least seven bytes, `game_extra[4*p +: 4]` uses byte 6 bits `{0, 2, 1, 3}`. On the M30 in SEGA mode (`0ca3:0024`), these are `{Z, L, C, R}` and the face buttons match their physical labels. Setting `SWAP_AB_XY=1` restores the previous long-report face-button order and also swaps those pairs on all other profiles and both ports.

In Switch mode, the M30's A/B/X/Y and Select/Start map directly to the corresponding outputs. Its D-pad can drive the left stick fields or the digital D-pad bits. For port `p`, `game_extra[4*p +: 4]` is `{Z, L, C, R}` in the usual `{LT, LB, RT, RB}` order. On a standard Switch layout these bits correspond to `{L, ZL, R, ZR}`.

The core targets directly attached devices and built-in report layouts. Non-boot HID gamepads skip boot protocol setup. A new layout usually requires a decoder mapping and may also need a microcode change for interface setup or endpoint selection. The receiver uses packet framing and leaves receive CRC16 unchecked.

### Tested devices

Tested as keyboard and mouse combos on `dualport`:

- Logitech Unifying receiver with keyboard and mouse
- TMK ADB converter (`feed:0adb`) with keyboard and mouse

#### Earlier hardware results

These devices were reported working with the previous implementation. Treat the list as a starting point for testing on `dualport`.

- 8BitDo Pro 3 with its bundled 2.4 GHz receiver
- 8BitDo Ultimate 2C Wireless with its bundled 2.4 GHz receiver
- Logitech Unifying receiver with Y-R0012 or K400r
- SpeedLink COMPETITION PRO Extra, Logitech F310 (`046d:c21d`), and a legacy Logitech low-speed mouse
- IBM NetVista Full Width Keyboard, Keychron C3 Pro, and Keychron K2
- Holtek PS/2 keyboard and mouse controller (`04d9:1400`)

The 8BitDo Retro Keyboard Receiver (`2dc8:5201`) and Retro 87 Adapter X (`2dc8:202e`) previously enumerated without delivering usable keyboard reports. The current boot-composite path has synthetic coverage. Hardware compatibility for those adapters remains unverified.

## Hardware examples

### IcePi Zero

The example uses a 50 MHz board clock and a PLL to supply the core with 60 MHz. It wires both USB ports and displays decoded input on the LEDs. To build the bitstream with Yosys, nextpnr-ecp5, and ecppack, run:

```sh
make -C examples/icepi-zero build
```

The `debug` target loads the FPGA with openFPGALoader. The `install` target writes flash. A bare `make` selects `debug`. The board schematic excerpt and example constraints show the USB frontend and pin mapping. [Example project](examples/icepi-zero) · [Pin constraints](examples/icepi-zero/icepi-zero.lpf)

![IcePi Zero USB frontend](doc/icepi_usb.png)

### EBAZ4205 and Xilinx

The Xilinx wrapper instantiates one shared two-port host. It accepts both USB ports in the `usb_clk` domain and delivers the existing keyboard, optional mouse, per-port gamepad, and connection error outputs in the application `clk` domain. Compile the wrapper and reset synchronizer alongside the core sources in Vivado with XPM CDC and FIFO support. Use the I/O buffer snippet and pin constraints as references when wiring the project top level. [Xilinx wrapper](Xilinx/usb_hid_host_dual.v) · [Reset synchronizer](Xilinx/util_reset_sync.v) · [I/O buffer snippet](Xilinx/system_top.v) · [Pin constraints](Xilinx/system_constr.xdc)

`DEBUG=1` selects physical port 0, `DEBUG=2` selects port 1, and `DEBUG=0` disables the debug stream. `DEBUG_MODE=0` captures the selected port's raw HID buffer on reports. Mode 1 logs connection status changes with `port_connected` in bits `[3:2]` and `connerr` in bits `[1:0]`. Mode 2 logs transitions on the selected port's USB lines. Each sample contains `typ`, both ports' D− and D+ inputs and outputs, and `usb_oe` in bits `[25:24]`, `[23:22]`, `[19:18]`, `[15:14]`, `[11:10]`, and `[1:0]`, respectively.

Earlier EBAZ4205 hardware tests covered the 8BitDo Ultimate 2C in D-Input and X-Input modes, a Logitech Unifying receiver and keyboard, the SpeedLink joystick, and a low-speed Logitech mouse. [EBAZ4205 demo project](https://github.com/m1nl/ebaz4205-hdmi-demo)

![Earlier EBAZ4205 hardware test](doc/ebaz4205_test.jpg)

## Microcode processor

The UKP instruction ROM has 2,048 byte-wide entries and an 11-bit address. Each instruction byte uses its low nibble to select the operation. The high nibble selects variants such as branch conditions and `SETTYPE`. The sequencer has a shared program counter and a two-entry return stack, with an eight-bit W register per port. The assembler aligns branch and call targets to eight-entry boundaries. [UKP implementation](rtl/ukp.sv) · [Microcode source](rom/ukp.s)

| Instructions | Role |
| --- | --- |
| `NEXTPORT`, `SETCONNECT`, `SETTYPE` | Select a port and update its connection or device type state. |
| `LDI`, `SUB`, `DEC`, `LOAD`, `SAVE` | Work with counters, captured descriptor bytes, and per-port state. |
| `OUT4`, `OUTB`, `OUTR`, `HIZ` | Drive the USB lines, serialize bytes, and release the bus. |
| `START`, `IN`, `IN_STATUS` | Mark a receive transaction, sample packets, and handle empty control status packets. |
| `WAIT`, `CALL`, `RET`, `B*` | Schedule work and control execution. |

`SAVE` copies a received byte into addresses 0–4. `LOAD` reads those registers back into W. Addresses 0–3 hold VID and PID in little-endian order, and address 4 holds a temporary descriptor byte. `LOAD 5` reads the current port's type. `SAVE 5` writes the port's gamepad profile from W (0 generic, 1 8BitDo Micro, 2 8BitDo D-Input, 3 X-Input, 4 SpeedLink PC, 5 SpeedLink Android, 6 THEC64, 7 Switch Pro). Addresses 6 and 7 hold the low and high bytes of the port's report mask. `SAVE` writes those bytes from W and `LOAD` reads them back. `OUTR` can serialize W, interrupt token fields with computed CRC5, and the CRC16 bytes for `SET_PROTOCOL`.

The scheduler alternates ports every 0.5 ms. During enumeration and polling, each active port receives a full-speed SOF or a low-speed keep-alive every 1 ms. The SOF frame number stays at zero.

After the first reset, the host requests up to 64 bytes of the device descriptor at address 0. It ACKs the first data packet, even if empty, and resets the device again without an OUT status stage. This avoids repeating IN requests after an empty probe from the 8BitDo M30 receiver.

The host then assigns address 1 and waits at least 2.5 ms after the SET_ADDRESS status stage. It requests up to 64 device descriptor bytes again, keeping the first 16 for VID/PID extraction, and reads 18 configuration descriptor bytes. Both reads at address 1 finish with OUT status.

Before `SET_CONFIGURATION`, the host probes strings on every supported device in [Linux order](https://github.com/torvalds/linux/blob/v7.0/drivers/usb/core/hub.c#L2369-L2383). It uses the fixed 8BitDo indexes for languages (0), product (2), manufacturer (1) and serial (3), LANGID `0x0409` for text and a request length of 255 bytes. These are best-effort probes. The host discards the first data packet, ACKs it and sends OUT status without fetching further packets. Missing strings, NAK, STALL and timeout do not block configuration.

After `SET_IDLE`, the host normally requests the first nine bytes of the HID report descriptor on interface 0 and discards the data. It retries the current stage on NAK and continues initialization on STALL or timeout. A persistent NAK can block both ports. Non-boot gamepads skip `SET_PROTOCOL`.

In Switch mode, the M30 sends more than nine bytes and repeatedly NAKs an early OUT status. Gamepads matching both VID `057e` and PID `2009` therefore skip this probe and go directly from `SET_IDLE` to the `80 04` command. The earlier device, configuration and string requests are unchanged.

For all X-Input devices, the host sends the LED command and requests 20 bytes from the vendor interface. After receiving all 20 bytes, it sends a zero-length DATA1 packet on endpoint 0 to complete the OUT status stage before polling. If the vendor request stalls or times out during setup or data transfer, the host skips the status stage and starts polling.

The LED command and vendor OUT status both retry on every NAK. ACK, STALL, or a receive timeout ends the loop. The host then proceeds to the vendor request after the LED command, or to polling after OUT status. A device that keeps returning NAK can delay input polling on both ports indefinitely because they share one sequencer.

Regenerate the listing, hex memory image, and raw binary after editing `ukp.s`:

```sh
(cd rom && python3 asukp.py)
```

The assembler writes `ukp.lst`, `usb_hid_host_rom.mem`, and
`usb_hid_host_rom.bin` in `rom/`. The binary contains the assembled bytes
without padding to the full ROM size.

The host uses the internal single-port ROM by default. [Generated listing](rom/ukp.lst)

### Updating microcode in-system

Set `DUAL_ROM=1` and include the dual-port ROM source in the build. Port A serves UKP instruction fetches. Port B lets an external controller read or write the same microcode memory, so it can load updated firmware without rebuilding the ROM or FPGA bitstream. `MEMORY_FILE` supplies the boot image in either mode. [Dual-port ROM](rtl/usb_hid_host_dual_rom.v)

| Port B signal | Purpose |
| --- | --- |
| `rom_b_clk` | Port B clock. Connect it to the controller's clock or to `clk` for a shared clock. |
| `rom_b_addr[10:0]` | Byte address in the microcode image. |
| `rom_b_en` | Enable a port B access on the rising edge of `rom_b_clk`. |
| `rom_b_we` | Write strobe. A write requires both `rom_b_en` and `rom_b_we` high. |
| `rom_b_din[7:0]` | Byte to write. |
| `rom_b_dout[7:0]` | Registered read data. The output holds its last value during writes and while `rom_b_en` is low. With `DUAL_ROM=0`, this output reads zero. |

Hold the host in `reset` while loading or patching an image. A fetch concurrent with a write to the same address has device-dependent behavior. Read back the programmed bytes before releasing reset, then let UKP start again at address zero. Updates persist across host reset. FPGA reconfiguration reloads `MEMORY_FILE`.

## Testbench

From the repository root, run the focused Icarus Verilog regressions:

```sh
python3 tb/test_control_read_status.py
python3 tb/test_arduino_keyboard.py
python3 tb/test_port_metadata.py
python3 tb/test_ukp_tx.py
```

These check control-read status, address recovery at both speeds, writable microcode readback and execution, AVR keyboard classification and report decoding, per-port metadata, transmit CRCs, fixed boot-composite polling, and disconnect release events. The address-recovery test uses the production frame timer.

The cocotb tests drive D+/D− through enumeration and the first report. They check a boot keyboard sending Left Shift + A and an M30 receiver returning an empty probe packet and a vendor request STALL. Run them with Verilator and cocotb.

```sh
python3 -m venv venv
source venv/bin/activate
python -m pip install -r tb/requirements.txt
make -C tb
```

The Verilator simulation uses accelerated frame timing. Open `tb/dump.vcd` in GTKWave to inspect the transactions. [Testbench notes](tb/README.md)

## Credits and references

- nand2mario wrote the original USB HID host core and its UKP microcode sequencer in 2023. [Original usb_hid_host core](https://github.com/nand2mario/usb_hid_host/) · [Original UKP RTL](https://github.com/nand2mario/usb_hid_host/blob/main/src/usb_hid_host.v)
- m1nl redesigned the core in 2026.
- Alastair M. Robinson added the shared dual-port architecture and initial combo-device support for the Pi-top keyboard and trackpad in 2026.
- The original design builds on hi631's Tang Nano 9K NES core and the UKP work in FPGA PC-8001. [hi631's implementation](https://qiita.com/hi631/items/4f263ca676e4be14b9f8) · [FPGA PC-8001 UKP](http://kwhr0.g2.xrea.com/hard/pc8001.html)
- Thanks to nitinseshadri for investigating the 8BitDo Micro D-Input report layout and report lengths. [@nitinseshadri](https://github.com/nitinseshadri)
- X-Input initialization references. [Linux xpad driver](https://github.com/torvalds/linux/blob/master/drivers/input/joystick/xpad.c) · [Jakob's controller investigation](https://jakob.space/blog/sorry-guys-i-have-to-troubleshoot-my-usb-drivers-before-i-can-play.html)
- USB and HID background. [USB in a Nutshell](https://www.beyondlogic.org/usbnutshell/usb1.shtml) · [OSDev USB HID](https://wiki.osdev.org/USB_Human_Interface_Devices) · [Understanding HID report descriptors](http://who-t.blogspot.com/2018/12/understanding-hid-report-descriptors.html)
- Apache License 2.0. [License](LICENSE)
