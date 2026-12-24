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

`default_nettype none
`timescale 1ns / 1ps
module hid #(
  parameter PORTS = 2,
  parameter FULL_SPEED = 1,
  parameter KEYBOARD_SUPPORT = 1,
  parameter MOUSE_SUPPORT = 1,
  parameter GAME_SUPPORT = 1,
  parameter SWAP_AB_XY = 0  // swap A/B and X/Y for all gamepad profiles
) (
  input wire clk,    // 60MHz clock when FULL_SPEED=1, otherwise 12MHz
  input wire reset,  // reset

  // key_*, mouse_*, game_* valid depending on typ
  output reg [1:0] typ,    // device type. 0: no device, 1: keyboard, 2: mouse, 3: gamepad
  output reg full_report,  // pulse after full report received from device

  input wire [PORTS-1:0] connerr,  // connection or protocol error

  // keyboard
  output reg [7:0] key_modifiers,
  output reg [7:0] key_0, key_1, key_2, key_3, key_4, key_5,

  // mouse
  output reg [2:0] mouse_btn,        // middle, right, left
  output reg signed [7:0] mouse_dx,  // signed 8-bit, valid during full_report pulse
  output reg signed [7:0] mouse_dy,  // signed 8-bit, valid during full_report pulse

  // gamepad
  output reg       game_l, game_r, game_u, game_d,                      // left right up down
  output reg       game_a, game_b, game_x, game_y, game_sel, game_sta,  // buttons
  output reg [3:0] game_extra,                                          // extra buttons

  // debug
  output wire [63:0] dbg_hid_report,  // last HID report

  input wire [PORTS-1:0] full_speed,

  input wire [$clog2(PORTS-1):0] port,
  input wire [PORTS*3-1:0] typ_next,

  input wire       ukprdy,
  input wire       ukpstb,
  input wire       ukpstart,
  input wire [7:0] ukpdat,
  input wire [2:0] addra,
  input wire [2:0] addrb,
  input wire [7:0] save_w,
  input wire       save,
  input wire       load,
  output reg [7:0] load_data,

  input wire [PORTS-1:0] connected
);

reg  [3:0] polling_interval;  // polling interval in ms
reg [15:0] report_mask;
reg [15:0] report_mask_cfg [PORTS-1:0];
reg [2:0] game_profile [PORTS-1:0];

localparam [2:0] GAME_GENERIC   = 3'd0;
localparam [2:0] GAME_8BIT_MICRO = 3'd1;
localparam [2:0] GAME_8BIT       = 3'd2;
localparam [2:0] GAME_XINPUT    = 3'd3;
localparam [2:0] GAME_SPEEDLINK = 3'd4;
localparam [2:0] GAME_SPEEDLINK_ANDROID = 3'd5;
localparam [2:0] GAME_THEC64 = 3'd6;
localparam [2:0] GAME_SWITCH_PRO = 3'd7;

reg [7:0] dat [0:7];  // data in last response (up to 8 bytes, wraps-around)
reg [3:0] rcvct;
reg [2:0] dat_idx;
reg [1:0] crc_tail;
reg       ukprdy_r;
reg [PORTS-1:0] connected_r;

reg report_valid;

reg [15:0] vidreg [PORTS-1:0];
reg [15:0] pidreg [PORTS-1:0];

// Assume standard AVR CDC + Keyboard firmware for Arduino/SparkFun VIDs.
// HID uses IN endpoint 4 and report ID 2 followed by an eight-byte key report.
// The captured CDC IAD bytes distinguish this layout from Caterina's 02/02/01.
// Sample before endpoint loads, which follow descriptor saving and recovery.

// (Now done in software)

`ifdef YOSYS
wire [2:0] nexttype = typ_next[port*3+2:port*3];
`else
wire [2:0] nexttype = port[0] ? typ_next[5:3] : typ_next[2:0];
`endif

wire arduino_keyboard = nexttype[2] & ~nexttype[1]; // Not mouse or gamepad

assign dbg_hid_report = {dat[7], dat[6], dat[5], dat[4], dat[3], dat[2], dat[1], dat[0]};

integer i;

wire [7:0] seldat = dat[addrb[2:0]];
reg [7:0] tmp;

// handle save and load instructions
always @(posedge clk) begin
  if (reset || connerr[port]) begin
    vidreg[port] <= 0;
    pidreg[port] <= 0;
  end else begin
    if (save) begin
      case (addra)
        3'd0 : vidreg[port][7:0] <= seldat;
        3'd1 : vidreg[port][15:8] <= seldat;
        3'd2 : pidreg[port][7:0] <= seldat;
        3'd3 : pidreg[port][15:8] <= seldat;
        3'd4 : tmp <= seldat;
        default : ;
      endcase
    end
  end
end

wire [15:0] vid = vidreg[port];
wire [15:0] pid = pidreg[port];

// SAVE 5–7 use W. SAVE 0–4 still copy bytes from the receive buffer.
always @(posedge clk) begin
  if (reset) begin
    for (integer p = 0; p < PORTS; p = p + 1) begin
      report_mask_cfg[p] <= 16'h00ff;
      game_profile[p] <= GAME_GENERIC;
    end
  end else if (connerr[port]) begin
    report_mask_cfg[port] <= 16'h00ff;
    game_profile[port] <= GAME_GENERIC;
  end else if (save) begin
    case (addra)
      3'd5: game_profile[port] <= save_w[2:0];
      3'd6: report_mask_cfg[port][7:0] <= save_w;
      3'd7: report_mask_cfg[port][15:8] <= save_w;
      default: ;
    endcase
  end
end

always @(posedge clk) begin
  case (addra)
    3'd0 : load_data <= vid[7:0];
    3'd1 : load_data <= vid[15:8];
    3'd2 : load_data <= pid[7:0];
    3'd3 : load_data <= pid[15:8];
    3'd4 : load_data <= tmp;
    3'd5 : load_data <= {5'b0, nexttype};
    3'd6 : load_data <= report_mask_cfg[port][7:0];
    3'd7 : load_data <= report_mask_cfg[port][15:8];
    default: load_data <= 8'bxxxxxxxx;
  endcase
end

integer j;

// handle ukp data from packets
always @(posedge clk) begin
  if (reset || connerr[port]) begin
    ukprdy_r     <= 0;
    connected_r  <= 0;
    typ          <= 0;
    rcvct        <= 0;
    report_valid <= 0;
    dat_idx      <= 0;
    crc_tail     <= 0;

  end else if (ukpstart) begin
    rcvct        <= 0;  // mark start of read transaction
    report_valid <= 1'b0;
    dat_idx      <= 0;
    crc_tail     <= 0;
    full_report  <= 1'b0;

  end else if (ukprdy) begin
    ukprdy_r    <= ukprdy;
    full_report <= 1'b0;

    if (ukpstb) begin
      rcvct <= rcvct + 1;

      // Zero-based strobe indices, including two trailing CRC bytes.
      case (nexttype)
        3'd1: if (rcvct == 4'd9) report_valid <= 1'b1;  // 8-byte boot keyboard
        3'd2: if (rcvct == 4'd4) report_valid <= 1'b1;  // 3-byte boot mouse
        default: report_valid <= 1'b1;  // assume any length is valid for other
      endcase

      if (crc_tail != 0)
        crc_tail <= crc_tail - 1;

      // record byte from a packet
      if (report_mask[rcvct]) begin
        dat[dat_idx] <= ukpdat;
        dat_idx      <= dat_idx + 1;
        crc_tail     <= crc_tail != 2 ? crc_tail + 1 : 2;
      end
    end
  end else begin
    ukprdy_r    <= ukprdy;
    connected_r <= connected;
    full_report <= 0;

    // individual packet received, ukprdy is not asserted
    if (ukprdy_r) begin
      // ignore CRC16, important when packets are split
      rcvct   <= rcvct - 2;
      // adjust dat index and cut-off CRC bytes
      dat_idx <= dat_idx - crc_tail;

      if (connected[port] && report_valid) begin
        typ         <= nexttype[1:0];
        full_report <= 1'b1;
      end
    end
  end

  // send empty report on connection state change
  if (reset || connerr[port] || (!connected[port] && connected_r[port])) begin
    for (j = 0; j < 8; j = j + 1)
      dat[j] <= 8'b0;
    typ         <= nexttype[1:0];
    full_report <= connerr[port] | (!connected[port] && connected_r[port]);
  end
end

// set report_mask
always @(posedge clk) begin
  if (!connected[port] || reset) begin  // Wrap-around when enumeration didn't finish
      report_mask <= 16'b1111111111111111;
  end else begin
    case (nexttype)
      3'd3, 3'd5, 3'd7: report_mask <= report_mask_cfg[port];
      3'd6: report_mask <= 16'h01fe;
      default: report_mask <= 16'h00ff;
    endcase
  end
end

// module outputs
reg [2:0] hat;
// At full_report, rcvct has already been adjusted for the CRC.
wire short_joystick = rcvct == 4'd3 || rcvct == 4'd4;

always @(*) begin
  {key_modifiers, key_0, key_1, key_2, key_3, key_4, key_5} = {8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00};
  {mouse_btn, mouse_dx, mouse_dy} = {3'b000, 8'h00, 8'h00};
  {game_l, game_r, game_u, game_d} = {1'b0, 1'b0, 1'b0, 1'b0};
  {game_y, game_x, game_b, game_a} = {1'b0, 1'b0, 1'b0, 1'b0};
  {game_sel, game_sta} = {1'b0, 1'b0};
  game_extra = 4'b0;
  hat = 3'b0;

  if (KEYBOARD_SUPPORT && typ == 1) begin
    {key_modifiers, key_0, key_1, key_2, key_3, key_4, key_5} = {dat[0], dat[2], dat[3], dat[4], dat[5], dat[6], dat[7]};

  end else if (MOUSE_SUPPORT && typ == 2) begin
    {mouse_btn, mouse_dx, mouse_dy} = {dat[0][2:0], dat[1], dat[2]};

  end else if (GAME_SUPPORT && typ == 3) begin
    case (game_profile[port])
      GAME_8BIT_MICRO: begin  // 8BitDo Micro in D-Input mode
        {game_y, game_x, game_b, game_a} = {dat[1][4:3], dat[1][1:0]};  // buttons
        {game_sel, game_sta} = {dat[2][2], dat[2][3]};                  // - +

        if (dat[0][3] == 1'b0) begin
          hat = dat[0][2:0];  // circular pattern
          game_u = (hat == 3'd0 || hat == 3'd1 || hat == 3'd7);
          game_d = (hat == 3'd3 || hat == 3'd4 || hat == 3'd5);
          game_l = (hat == 3'd5 || hat == 3'd6 || hat == 3'd7);
          game_r = (hat == 3'd1 || hat == 3'd2 || hat == 3'd3);
        end

        // L2, L, R2, R
        game_extra = {dat[2][0], dat[1][6], dat[2][1], dat[1][7]};
      end
      GAME_8BIT: begin  // 8BitDo, assume generic D-Input
        {game_y, game_x, game_b, game_a} = {dat[1][4:3], dat[1][1:0]};  // buttons
        {game_sel, game_sta} = {dat[2][2], dat[2][3]};                  // - +

        if (dat[3][3:0] != 4'hf) begin
          hat = dat[3][2:0];  // circular pattern
          game_u = (hat == 3'd0 || hat == 3'd1 || hat == 3'd7);
          game_d = (hat == 3'd3 || hat == 3'd4 || hat == 3'd5);
          game_l = (hat == 3'd5 || hat == 3'd6 || hat == 3'd7);
          game_r = (hat == 3'd1 || hat == 3'd2 || hat == 3'd3);
        end

        // lt, lb, rt, rb
        game_extra = {dat[2][0], dat[1][6], dat[2][1], dat[1][7]};
      end
      GAME_XINPUT: begin  // Xbox 360 - compatible (X-Input)
        if (dat[0] == 8'h00) begin  // valid pad data
          {game_y, game_x, game_b, game_a} = dat[2][7:4];  // buttons
          {game_sel, game_sta} = {dat[1][5], dat[1][4]};   // - +

          {game_r, game_l, game_d, game_u} = {dat[1][3:0]};  // d-pad

          // map analog stick as d-pad
          game_r = game_r || (dat[5][7] == 1'b0 &&  |dat[5][6:5]);
          game_l = game_l || (dat[5][7] == 1'b1 && ~&dat[5][6:5]);
          game_u = game_u || (dat[6][7] == 1'b0 &&  |dat[6][6:5]);
          game_d = game_d || (dat[6][7] == 1'b1 && ~&dat[6][6:5]);

          // l2, l1, r2, r1
          game_extra = {(|dat[3]), dat[2][0], (|dat[4]), dat[2][1]};
        end
      end
      GAME_SWITCH_PRO: begin  // Report 0x30, wire bytes 0, 3, 4, 5, 7, 8
        if (dat[0] == 8'h30 && rcvct >= 4'd9) begin
          {game_a, game_b, game_x, game_y} = dat[1][3:0];
          {game_sta, game_sel} = dat[2][1:0];
          // M30 Z, L, C, R occupy the LT, LB, RT, RB slots.
          game_extra = {dat[3][6], dat[3][7], dat[1][6], dat[1][7]};

          // The M30 sends its D-pad as the packed 12-bit left stick.
          game_l = dat[3][3] || dat[4][3:2] == 2'b00;
          game_r = dat[3][2] || dat[4][3:2] == 2'b11;
          game_u = dat[3][1] || dat[5][7:6] == 2'b11;
          game_d = dat[3][0] || dat[5][7:6] == 2'b00;
        end
      end
      GAME_SPEEDLINK, GAME_SPEEDLINK_ANDROID: begin
        // Both profiles pack buttons, X, Y. Android uses wire bytes 0, 3, 4.
        if (game_profile[port] == GAME_SPEEDLINK_ANDROID)
          {game_y, game_x, game_b, game_a} = {dat[0][1], dat[0][4], dat[0][0], dat[0][3]};
        else
          {game_y, game_x, game_b, game_a} = {dat[0][2], dat[0][0], dat[0][3], dat[0][1]};

        {game_l, game_r} = {dat[1][7:6] == 2'b00, dat[1][7:6] == 2'b11};
        {game_u, game_d} = {dat[2][7:6] == 2'b00, dat[2][7:6] == 2'b11};
      end
      default: begin
        if (short_joystick || game_profile[port] == GAME_THEC64) begin
          {game_l, game_r} = {dat[0][7:6] == 2'b00, dat[0][7:6] == 2'b11};
          {game_u, game_d} = {dat[1][7:6] == 2'b00, dat[1][7:6] == 2'b11};
        end else begin
          {game_l, game_r} = {dat[3][7:6] == 2'b00, dat[3][7:6] == 2'b11};
          {game_u, game_d} = {dat[4][7:6] == 2'b00, dat[4][7:6] == 2'b11};
        end

        if (short_joystick) begin  // DB9 adapters and legacy Competition Pro
          {game_y, game_x, game_b, game_a} = dat[2][3:0];
        end else begin  // SNES-style pads and THEC64
          {game_a, game_b} = {dat[5][6], dat[5][5]};
          {game_x, game_y} = {dat[5][7], dat[5][4]};
          {game_sel, game_sta} = {dat[6][4], dat[6][5]};
          // Byte 6 is payload only for reports of at least seven bytes.
          if (rcvct >= 4'd7)
            game_extra = {dat[6][0], dat[6][2], dat[6][1], dat[6][3]};  // Z, L, C, R
        end
      end
    endcase

    if (SWAP_AB_XY)
      {game_a, game_b, game_x, game_y} = {game_b, game_a, game_y, game_x};
  end
end

endmodule

// vim:ts=2 sw=2 tw=120 et
