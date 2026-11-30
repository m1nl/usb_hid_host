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
  input wire cs,     // chip select

  input  wire [PORTS-1:0] usb_dm_i, usb_dp_i,  // USB D- and D+
  output wire [PORTS-1:0] usb_dm_o, usb_dp_o,  // USB D- and D+
  output wire [PORTS-1:0] usb_oe,              // USB OE

  // key_*, mouse_*, game_* valid depending on typ
  output reg  [1:0] typ,    // device type. 0: no device, 1: keyboard, 2: mouse, 3: gamepad
  output wire full_report,  // pulse after full report received from device
  output wire [PORTS-1:0] connerr,      // connection or protocol error
  output wire [PORTS-1:0] busy,

  // keyboard
  output reg [7:0] key_modifiers,
  output reg [7:0] key_0, key_1, key_2, key_3, key_4, key_5,

  // mouse
  output reg [2:0] mouse_btn,        // middle, right, left
  output reg signed [7:0] mouse_dx,  // signed 8-bit, valid during full_report pulse
  output reg signed [7:0] mouse_dy,  // signed 8-bit, valid during full_report pulse

  // gamepad
  output wire [PORTS-1:0] game_l, game_r, game_u, game_d,                      // left right up down
  output wire [PORTS-1:0] game_a, game_b, game_x, game_y, game_sel, game_sta,  // buttons
  output wire [PORTS*4-1:0] game_extra,                                          // extra buttons

  // debug
  output wire [63:0] dbg_hid_report,  // last HID report

  // rom
  output wire [10:0] rom_addr,
  input  wire [7:0] rom_dout,
  output wire       rom_en,
  output wire [PORTS-1:0] full_speed
);

reg jtag_reset=0;

wire ukprdy;
wire ukpstb;
wire ukpstart;
wire [7:0] ukpdat;
wire [3:0] addra;
wire [3:0] addrb;
wire save;
wire load;
wire [PORTS-1:0] connected;
wire [7:0] load_data;

integer ldm_j;

wire [PORTS*4-1:0] typ_next;
wire [PORTS-1:0] portsel;
wire [$clog2(PORTS-1):0] port;

ukp #(
  .PORTS(PORTS),
  .FULL_SPEED(FULL_SPEED)
) ukp (
  .reset(reset | jtag_reset),
  .clk(clk),
  .cs(cs),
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
  .busy(busy),
  .rom_addr(rom_addr),
  .rom_dout(rom_dout),
  .rom_en(rom_en),
  .typ(typ_next),
  .portsel(portsel),
  .port(port)
);

wire [63:0] dbgreport;
wire [1:0] type;
wire [7:0] keys [5:0];
wire [7:0] keymods;
wire [7:0] mousedx;
wire [7:0] mousedy;
wire [2:0] mousebtn;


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
  .cs(cs),

  .typ(type),
  .full_report(full_report),
  .connerr(connerr),

  .key_modifiers(keymods),
  .key_0(keys[0]), .key_1(keys[1]), .key_2(keys[2]), .key_3(keys[3]), .key_4(keys[4]), .key_5(keys[5]),  

  .mouse_btn(mousebtn),
  .mouse_dx(mousedx),
  .mouse_dy(mousedy),
  
  .game_l(game_l),
  .game_r(game_r),
  .game_u(game_u),
  .game_d(game_d),

  .game_a(game_a),
  .game_b(game_b),
  .game_x(game_x),
  .game_y(game_y),
  .game_sel(game_sel),
  .game_sta(game_sta),
  .game_extra(game_extra),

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

// Priority encode outputs:

always @(posedge clk) begin  
  if(full_report) begin
    if(type==2'b01) begin
      key_0 <= keys[0];
      key_1 <= keys[1];
      key_2 <= keys[2];
      key_3 <= keys[3];
      key_4 <= keys[4];
      key_5 <= keys[5];
      key_modifiers <= keymods;
    end
    
    if(type==2'b10) begin
      mouse_dx <= mousedx;
      mouse_dy <= mousedy;
      mouse_btn <= mousebtn;
    end
    
    if(type==2'b11) begin
// FIXME - latch gamepad outputs here
    end

    typ <= type;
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
