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
  parameter FORCE_ARDUINO_KEYBOARD = 0  // assume CDC + Keyboard for Arduino/SparkFun VIDs
) (
  input wire clk,    // 60MHz clock when FULL_SPEED=1, otherwise 12MHz
  input wire reset,  // reset

  input  wire [PORTS-1:0] usb_dm_i, usb_dp_i,  // USB D- and D+
  output wire [PORTS-1:0] usb_dm_o, usb_dp_o,  // USB D- and D+
  output wire [PORTS-1:0] usb_oe,              // USB OE

  // key_*, mouse_*, game_* valid depending on typ
  output reg  [1:0] typ,    // device type. 0: no device, 1: keyboard, 2: mouse, 3: gamepad
  output reg  full_report,  // pulse after full report received from device
  output wire [PORTS-1:0] connerr,      // connection or protocol error

  // keyboard
  output reg [7:0] key_modifiers,
  output reg [7:0] key_0, key_1, key_2, key_3, key_4, key_5,

  // mouse
  output reg [2:0] mouse_btn,        // middle, right, left
  output reg signed [7:0] mouse_dx,  // signed 8-bit, valid during full_report pulse
  output reg signed [7:0] mouse_dy,  // signed 8-bit, valid during full_report pulse

  // gamepad
  output reg [PORTS-1:0] game_l, game_r, game_u, game_d,                      // left right up down
  output reg [PORTS-1:0] game_a, game_b, game_x, game_y, game_sel, game_sta,  // buttons
  output reg [PORTS*4-1:0] game_extra,                                          // extra buttons

  // debug
  output wire [63:0] dbg_hid_report  // last HID report
);

reg jtag_reset=0;

wire [PORTS-1:0] full_speed;

wire ukprdy;
wire ukpstb;
wire ukpstart;
wire [7:0] ukpdat;
wire [2:0] addra;
wire [2:0] addrb;
wire save;
wire load;
wire [PORTS-1:0] connected;
wire [7:0] load_data;
wire full_report_i;

integer ldm_j;

wire [PORTS*3-1:0] typ_next;
wire [PORTS-1:0] portsel;
wire [$clog2(PORTS-1):0] port;

// rom
wire [10:0] rom_addr;
wire [7:0] rom_dout;
wire       rom_en;

usb_hid_host_rom rom (
  .clk(clk),
  .addr(rom_addr),
  .dout(rom_dout),
  .en(rom_en)
);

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
  .portsel(portsel),
  .port(port)
);

wire [1:0] hidtype;
wire [7:0] keys [5:0];
wire [7:0] keymods;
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
  .XINPUT_SWAP_AB_XY(XINPUT_SWAP_AB_XY),
  .FORCE_ARDUINO_KEYBOARD(FORCE_ARDUINO_KEYBOARD)
) hid1 (
  .clk(clk),
  .reset(reset),

  .typ(hidtype),
  .full_report(full_report_i),
  .connerr(connerr),

  .key_modifiers(keymods),
  .key_0(keys[0]), .key_1(keys[1]), .key_2(keys[2]), .key_3(keys[3]), .key_4(keys[4]), .key_5(keys[5]),  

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
  
  .portsel(portsel),
  .port(port),
  .typ_next(typ_next),
  .ukprdy(ukprdy),
  .ukpstb(ukpstb),
  .ukpstart(ukpstart),
  .ukpdat(ukpdat),
  .addra(addra),
  .addrb(addrb),
  .save(save),
  .load(load),
  .load_data(load_data),
  .connected(connected)
);

// latch outputs:

integer i;

always @(posedge clk) begin  
  full_report <= 1'b0;

  if(full_report_i) begin
    if(hidtype==2'b01) begin
      key_0 <= keys[0];
      key_1 <= keys[1];
      key_2 <= keys[2];
      key_3 <= keys[3];
      key_4 <= keys[4];
      key_5 <= keys[5];
      key_modifiers <= keymods;
    end
    
    if(hidtype==2'b10) begin
      mouse_dx <= mousedx;
      mouse_dy <= mousedy;
      mouse_btn <= mousebtn;
    end
    
    if(hidtype==2'b11) begin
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
      if(port[0])
        game_extra[7:4] <= game_extra_i;
      else
        game_extra[3:0] <= game_extra_i;
`endif
    end

    typ <= hidtype;
    full_report <= 1'b1;
  end      

  if(reset) begin
    key_modifiers <= 0;
    key_0 <= 0;
    key_1 <= 0;
    key_2 <= 0;
    key_3 <= 0;
    key_4 <= 0;
    key_5 <= 0;
    mouse_dx <= 0;
    mouse_dy <= 0;
    mouse_btn <= 0;
    typ <= 2'b00;
  end

  for(i=0;i<PORTS;++i) begin
    if(reset || !connected[i]) begin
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
      game_extra[i] <= 0;
    end
  end
end


`ifdef JTAG_DEBUG

wire [69:0] cap_d;
wire [31:0] user_q;
wire user_upd;
assign cap_d[1:0] = typ_next[1:0];
assign cap_d[3:2] = typ_next[5:4];
assign cap_d[6:4] = mousebtn;
assign cap_d[11:10] = usb_oe;
assign cap_d[13:12] = usb_dm_o;
assign cap_d[15:14] = usb_dp_o;
assign cap_d[17:16] = usb_dm_i;
assign cap_d[19:18] = usb_dp_i;
assign cap_d[29:20] = rom_addr;
assign cap_d[31:30] = connected;
assign cap_d[33:32] = load;
assign cap_d[35:34] = 0;
assign cap_d[43:36] = load_data;
assign cap_d[51:44] = typ_next;
assign cap_d[52] = full_report;
assign cap_d[53] = port;
assign cap_d[55:54] = portsel;
assign cap_d[59:56] = 0;
assign cap_d[60] = save;
assign cap_d[61] = ukpstart;
assign cap_d[62] = ukprdy;
assign cap_d[63] = ukpstb;
assign cap_d[65:64] = full_speed;
assign cap_d[66] = rom_en;
assign cap_d[67] = jtag_reset;
assign cap_d[69:68] = connerr;

jcapture #(.capturewidth(70),.capturedepth(11)) cap (
  .clk(clk),
  .reset_n(~reset),
  .stb(rom_en),
  .capture_d(cap_d),
  .user_d(0),
  .user_q(user_q),
  .user_update(user_upd)
);

always @(posedge clk) begin
  if(user_upd)
    jtag_reset <= user_q[0];
end
`else
always @(*)
  jtag_reset <= 1'b0;
`endif

endmodule

// vim:ts=2 sw=2 tw=120 et
