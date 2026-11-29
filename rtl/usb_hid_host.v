// ---------------------------------------------------------------------------
// Copyright 2023 nand2mario
// Copyright 2026 Mateusz Nalewajski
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
  output wire  [1:0] full_report,  // pulse after full report received from device
  output wire [1:0] connerr,      // connection or protocol error
  output wire [1:0] busy,

  // keyboard
  output reg [7:0] key_modifiers,
  output reg [7:0] key_0, key_1, key_2, key_3, key_4, key_5,

  // mouse
  output reg [2:0] mouse_btn,        // middle, right, left
  output reg signed [7:0] mouse_dx,  // signed 8-bit, valid during full_report pulse
  output reg signed [7:0] mouse_dy,  // signed 8-bit, valid during full_report pulse

  // gamepad
  output wire [1:0] game_l, game_r, game_u, game_d,                      // left right up down
  output wire [1:0] game_a, game_b, game_x, game_y, game_sel, game_sta,  // buttons
  output wire [7:0] game_extra,                                          // extra buttons

  // debug
  output reg [63:0] dbg_hid_report,  // last HID report
  output reg [63:0] dbg_hid_regs,    // internal regs

  // rom
  output wire [10:0] rom_addr,
  input  wire [7:0] rom_dout,
  output wire       rom_en,
  output wire [PORTS-1:0] full_speed
);

reg jtag_reset=0;

wire [PORTS-1:0] ukprdy;
wire [PORTS-1:0] ukpstb;
wire [PORTS-1:0] ukpstart;
wire [7:0] ukpdat;
wire [3:0] addra;
wire [3:0] addrb;
wire [PORTS-1:0] save;
wire [PORTS-1:0] load;
wire [PORTS-1:0] connected;
wire [7:0] load_data [PORTS-1:0];

reg [$clog2(PORTS):0] loadport;

wire [7:0] load_data_mux = load_data[loadport];

integer ldm_j;

always @(posedge clk) begin
  for(ldm_j=0;ldm_j<PORTS;++ldm_j) begin
    if(load[ldm_j])
      loadport <= ldm_j;
  end
end

wire [PORTS*4-1:0] typ_next;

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
  .load_data(load_data_mux),
  .connected(connected),
  .full_speed(full_speed),
  .connerr(connerr),
  .busy(busy),
  .rom_addr(rom_addr),
  .rom_dout(rom_dout),
  .rom_en(rom_en),
  .typ(typ_next)
);

wire [63:0] dbgreport [PORTS-1:0];
wire [63:0] dbgregs [PORTS-1:0];
wire [7:0] type [PORTS-1:0];
wire [7:0] keys [PORTS*6-1:0];
wire [7:0] keymods [PORTS-1:0];
wire [7:0] mousedx [PORTS-1:0];
wire [7:0] mousedy [PORTS-1:0];
wire [2:0] mousebtn [PORTS-1:0];


// FIXME instantiate these in a loop

genvar i;
for(i=0;i<PORTS;++i) begin : hidloop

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

  .typ(type[i]),
  .full_report(full_report[i]),
  .connerr(connerr[i]),

  .key_modifiers(keymods[i]),
  .key_0(keys[i*6]),.key_1(keys[i*6+1]), .key_2(keys[i*6+2]), .key_3(keys[i*6+3]), .key_4(keys[i*6+4]), .key_5(keys[i*6+5]),  

  .mouse_btn(mousebtn[i]),
  .mouse_dx(mousedx[i]),
  .mouse_dy(mousedy[i]),
  
  .game_l(game_l[i]),
  .game_r(game_r[i]),
  .game_u(game_u[i]),
  .game_d(game_d[i]),

  .game_a(game_a[i]),
  .game_b(game_b[i]),
  .game_x(game_x[i]),
  .game_y(game_y[i]),
  .game_sel(game_sel[i]),
  .game_sta(game_sta[i]),
  .game_extra(game_extra[i*4+3:i*4]),

  .dbg_hid_report(dbgreport[i]),
  .dbg_hid_regs(dbgregs[i]),

  .full_speed(full_speed[i]),
  
  .typ_next(typ_next[i*4+3:i*4]),
  .ukprdy(ukprdy[i]),
  .ukpstb(ukpstb[i]),
  .ukpstart(ukpstart[i]),
  .ukpdat(ukpdat),
  .addra(addra),
  .addrb(addrb),
  .save(save[i]),
  .load(load[i]),
  .load_data(load_data[i]),
  .connected(connected[i])
);

end

// Priority encode outputs:
integer j;

always @(posedge clk) begin  
  for(j=0;j<PORTS;++j) begin : keyloop
    if(full_report[j]) begin
      if(type[j]==2'b01) begin
        key_0 <= keys[j*6];
        key_1 <= keys[j*6+1];
        key_2 <= keys[j*6+2];
        key_3 <= keys[j*6+3];
        key_4 <= keys[j*6+4];
        key_5 <= keys[j*6+5];
        key_modifiers <= keymods[j];
        typ <= type[j];
      end
      
      if(type[j]==2'b10) begin
        mouse_dx <= mousedx[j];
        mouse_dy <= mousedy[j];
        mouse_btn <= mousebtn[j];
        typ <= type[j];
      end
      
      if(type[j]==2'b11) begin
        typ <= type[j];
      end

      if(full_report[j]) begin
        dbg_hid_report <= dbgreport[j];
        dbg_hid_regs <= dbgregs[j];
      end
    end      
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
    dbg_hid_report <= 0;
    dbg_hid_regs <= 0;
    typ <= 2'b00;  
  end

end

`ifdef JTAG_DEBUG

wire [69:0] cap_d;
wire [31:0] user_q;
wire user_upd;
assign cap_d[1:0] = type[0];
assign cap_d[3:2] = type[1];
assign cap_d[6:4] = mousebtn[0];
assign cap_d[9:7] = mousebtn[1];
assign cap_d[11:10] = usb_oe;
assign cap_d[13:12] = usb_dm_o;
assign cap_d[15:14] = usb_dp_o;
assign cap_d[17:16] = usb_dm_i;
assign cap_d[19:18] = usb_dp_i;
assign cap_d[29:20] = rom_addr;
assign cap_d[31:30] = connected;
assign cap_d[33:32] = load;
assign cap_d[35:34] = loadport;
assign cap_d[43:36] = load_data[0];
assign cap_d[51:44] = load_data[1];
assign cap_d[59:52] = load_data_mux;
assign cap_d[61:60] = save;
assign cap_d[63:62] = ukprdy;
assign cap_d[65:64] = ukpstb;
assign cap_d[67:66] = full_speed;
assign cap_d[68] = rom_en;
assign cap_d[69] = jtag_reset;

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
