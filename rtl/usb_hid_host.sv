// ---------------------------------------------------------------------------
// Copyright 2023 nand2mario
// Copyright 2026 Mateusz Nalewajski
// Copyright 2026 Alastair M. Robinson
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//
// SPDX-License-Identifier: Apache-2.0
// ---------------------------------------------------------------------------

`undef JTAG_DEBUG
`default_nettype none
`timescale 1ns / 1ps
module usb_hid_host #(
  parameter PORTS = 2,
  parameter FULL_SPEED = 1,
  parameter KEYBOARD_SUPPORT = 1,
  parameter MOUSE_SUPPORT = 1,
  parameter GAME_SUPPORT = 1,
  parameter XINPUT_SWAP_AB_XY = 0,  // swap A/B and X/Y for all XInput devices
  parameter MEMORY_FILE = "usb_hid_host_rom.mem",
  parameter DUAL_ROM = 0
) (
  input wire clk,    // 60MHz clock when FULL_SPEED=1, otherwise 12MHz
  input wire reset,  // reset

  input  wire [PORTS-1:0] usb_dm_i,  // USB D-
  input  wire [PORTS-1:0] usb_dp_i,  // USB D+
  output wire [PORTS-1:0] usb_dm_o,  // USB D-
  output wire [PORTS-1:0] usb_dp_o,  // USB D+
  output wire [PORTS-1:0] usb_oe,    // USB OE

  // key_*, mouse_*, game_* valid depending on typ
  output reg  [1:0] typ,                        // device type. 0: no device, 1: keyboard, 2: mouse, 3: gamepad
  output reg  full_report,                      // pulse after full report received from device
  output reg  [$clog2(PORTS-1):0] report_port,  // physical port, valid with full_report
  output wire [PORTS-1:0] connerr,              // connection or protocol error
  output wire [PORTS-1:0] port_connected,       // enumerated ports without connection errors

  // keyboard
  output reg [7:0] key_modifiers,
  output reg [7:0] key_0,
  output reg [7:0] key_1,
  output reg [7:0] key_2,
  output reg [7:0] key_3,
  output reg [7:0] key_4,
  output reg [7:0] key_5,

  // mouse
  output reg [2:0] mouse_btn,        // middle, right, left
  output reg signed [7:0] mouse_dx,  // signed 8-bit, valid during full_report pulse
  output reg signed [7:0] mouse_dy,  // signed 8-bit, valid during full_report pulse

  // gamepad
  output reg [PORTS-1:0] game_l,
  output reg [PORTS-1:0] game_r,
  output reg [PORTS-1:0] game_u,
  output reg [PORTS-1:0] game_d,
  output reg [PORTS-1:0] game_a,
  output reg [PORTS-1:0] game_b,
  output reg [PORTS-1:0] game_x,
  output reg [PORTS-1:0] game_y,
  output reg [PORTS-1:0] game_sel,
  output reg [PORTS-1:0] game_sta,
  output reg [PORTS*4-1:0] game_extra,  // extra buttons

  // debug
  output wire [63:0] dbg_hid_report,  // last HID report

  // Microcode update port, synchronous to rom_b_clk (DUAL_ROM=1).
  input  wire [10:0] rom_b_addr,
  input  wire  [7:0] rom_b_din,
  output wire  [7:0] rom_b_dout,
  input  wire        rom_b_en,
  input  wire        rom_b_we,
  input  wire        rom_b_clk
);

`ifdef JTAG_DEBUG
reg jtag_reset = 1'b0;
`else
wire jtag_reset = 1'b0;
`endif

wire [PORTS-1:0] full_speed;

wire ukprdy;
wire ukpstb;
wire ukpstart;
wire [7:0] ukpdat;
wire [2:0] addra;
wire [2:0] addrb;
wire [7:0] save_w;

wire save;
wire load;

wire [PORTS-1:0] connected;
wire [7:0] load_data;
wire full_report_i;

integer ldm_j;

wire [PORTS*3-1:0] typ_next;
wire [$clog2(PORTS-1):0] port;

// rom
wire [10:0] rom_addr;
wire  [7:0] rom_dout;
wire        rom_en;

generate
  if (DUAL_ROM) begin : dual_rom
    usb_hid_host_dual_rom #(
      .MEMORY_FILE(MEMORY_FILE)
    ) rom (
      .clk(clk),
      .addra(rom_addr),
      .douta(rom_dout),
      .ena(1'b1),
      .clkb(rom_b_clk),
      .addrb(rom_b_addr),
      .doutb(rom_b_dout),
      .enb(rom_b_en),
      .dinb(rom_b_din),
      .web(rom_b_we)
    );
  end else begin : single_rom
    assign rom_b_dout = 8'b0;

    usb_hid_host_rom #(
      .MEMORY_FILE(MEMORY_FILE)
    ) rom (
      .clk(clk),
      .addr(rom_addr),
      .dout(rom_dout),
      .en(1'b1)  // helps with timing pressure on congested devices
    );
  end
endgenerate

ukp #(
  .PORTS(PORTS),
  .FULL_SPEED(FULL_SPEED)
) ukp (
  .reset(reset | jtag_reset),
  .clk(clk),
  .usb_dp_i(usb_dp_i),
  .usb_dm_i(usb_dm_i),
  .usb_dp_o(usb_dp_o),
  .usb_dm_o(usb_dm_o),
  .usb_oe(usb_oe),
  .ukprdy(ukprdy),
  .ukpstb(ukpstb),
  .ukpstart(ukpstart),
  .ukpdat(ukpdat),
  .addra(addra),
  .addrb(addrb),
  .save(save),
  .save_w(save_w),
  .load(load),
  .load_data(load_data),
  .connected(connected),
  .full_speed(full_speed),
  .connerr(connerr),
  .busy(),
  .rom_addr(rom_addr),
  .rom_dout(rom_dout),
  .rom_en(rom_en),
  .typ(typ_next),
  .port(port)
);

wire [1:0] hidtype;

wire [7:0] keys [5:0];
wire [7:0] key_modifiers_i;

wire [7:0] mousedx;
wire [7:0] mousedy;
wire [2:0] mousebtn;

wire game_l_i;
wire game_r_i;
wire game_u_i;
wire game_d_i;
wire game_a_i;
wire game_b_i;
wire game_x_i;
wire game_y_i;
wire game_sel_i;
wire game_sta_i;
wire [3:0] game_extra_i;

hid #(
  .FULL_SPEED(FULL_SPEED),
  .KEYBOARD_SUPPORT(KEYBOARD_SUPPORT),
  .MOUSE_SUPPORT(MOUSE_SUPPORT),
  .GAME_SUPPORT(GAME_SUPPORT),
  .XINPUT_SWAP_AB_XY(XINPUT_SWAP_AB_XY)
) hid1 (
  .clk(clk),
  .reset(reset),

  .typ(hidtype),
  .full_report(full_report_i),
  .connerr(connerr),

  .key_modifiers(key_modifiers_i),
  .key_0(keys[0]),
  .key_1(keys[1]),
  .key_2(keys[2]),
  .key_3(keys[3]),
  .key_4(keys[4]),
  .key_5(keys[5]),

  .mouse_btn(mousebtn),
  .mouse_dx(mousedx),
  .mouse_dy(mousedy),

  .game_l(game_l_i),
  .game_r(game_r_i),
  .game_u(game_u_i),
  .game_d(game_d_i),

  .game_a(game_a_i),
  .game_b(game_b_i),
  .game_x(game_x_i),
  .game_y(game_y_i),
  .game_sel(game_sel_i),
  .game_sta(game_sta_i),
  .game_extra(game_extra_i),

  .dbg_hid_report(dbg_hid_report),

  .full_speed(full_speed),

  .port(port),
  .typ_next(typ_next),
  .ukprdy(ukprdy),
  .ukpstb(ukpstb),
  .ukpstart(ukpstart),
  .ukpdat(ukpdat),
  .addra(addra),
  .addrb(addrb),
  .save(save),
  .save_w(save_w),
  .load(load),
  .load_data(load_data),
  .connected(connected)
);

// latch outputs
integer i;

reg [$clog2(PORTS-1):0] keyboard_port;
reg [$clog2(PORTS-1):0] mouse_port;
reg keyboard_active;
reg mouse_active;

wire [PORTS-1:0] port_down = ~connected | connerr;
assign port_connected = ~port_down;

wire report_ready = full_report_i && (!port_down[port] || hidtype == 2'b11);

// leave an idle cycle between the two releases from a composite device.
wire release_slot = !report_ready && !full_report;
wire release_keyboard = release_slot && keyboard_active && port_down[keyboard_port];
wire release_mouse = release_slot && !release_keyboard && mouse_active && port_down[mouse_port];

always @(posedge clk) begin
  full_report <= 1'b0;

  if (report_ready) begin
    if (hidtype == 2'b01) begin
      key_0 <= keys[0];
      key_1 <= keys[1];
      key_2 <= keys[2];
      key_3 <= keys[3];
      key_4 <= keys[4];
      key_5 <= keys[5];
      key_modifiers <= key_modifiers_i;
      keyboard_port <= port;
      keyboard_active <= 1'b1;
    end

    if (hidtype == 2'b10) begin
      mouse_dx <= mousedx;
      mouse_dy <= mousedy;
      mouse_btn <= mousebtn;
      mouse_port <= port;
      mouse_active <= 1'b1;
    end

    if (hidtype == 2'b11) begin
      game_l[port] <= game_l_i;
      game_r[port] <= game_r_i;
      game_u[port] <= game_u_i;
      game_d[port] <= game_d_i;
      game_a[port] <= game_a_i;
      game_b[port] <= game_b_i;
      game_x[port] <= game_x_i;
      game_y[port] <= game_y_i;
      game_sta[port] <= game_sta_i;
      game_sel[port] <= game_sel_i;
`ifdef YOSYS
      game_extra[port*4+3:port*4] <= game_extra_i;
`else
      if (port[0])
        game_extra[7:4] <= game_extra_i;
      else
        game_extra[3:0] <= game_extra_i;
`endif
    end

    typ <= hidtype;
    report_port <= port;
    full_report <= 1'b1;
  end else if (release_keyboard || release_mouse) begin
    typ <= release_keyboard ? 2'b01 : 2'b10;
    report_port <= release_keyboard ? keyboard_port : mouse_port;
    full_report <= 1'b1;
  end

  if (reset || release_keyboard) begin
    {key_modifiers, key_0, key_1, key_2, key_3, key_4, key_5} <= 56'b0;
    keyboard_active <= 1'b0;
  end
  if (reset || release_mouse) begin
    {mouse_btn, mouse_dx, mouse_dy} <= 19'b0;
    mouse_active <= 1'b0;
  end
  if (reset) begin
    typ <= 2'b00;
    report_port <= 0;
    full_report <= 1'b0;
  end

  for(i = 0; i < PORTS; ++i) begin
    if (reset || port_down[i]) begin
      game_u[i] <= 0;
      game_d[i] <= 0;
      game_l[i] <= 0;
      game_r[i] <= 0;
      game_a[i] <= 0;
      game_b[i] <= 0;
      game_x[i] <= 0;
      game_y[i] <= 0;
      game_sta[i] <= 0;
      game_sel[i] <= 0;
      game_extra[4*i +: 4] <= 4'b0;
    end
  end
end

`ifdef JTAG_DEBUG
wire [71:0] cap_d;
wire [31:0] user_q;

wire user_upd;

assign cap_d[63:0] = dbg_hid_report;
assign cap_d[69:64] = typ_next;
assign cap_d[70] = full_report_i;
assign cap_d[71] = port;

jcapture #(.capturewidth(72),.capturedepth(11)) cap (
  .clk(clk),
  .reset_n(~reset),
  .stb(rom_en),
  .capture_d(cap_d),
  .user_d(0),
  .user_q(user_q),
  .user_update(user_upd)
);

always @(posedge clk) begin
  if (user_upd)
    jtag_reset <= user_q[0];
end
`endif

endmodule

// vim:ts=2 sw=2 tw=120 et
