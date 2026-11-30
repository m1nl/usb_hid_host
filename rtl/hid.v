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
  parameter XINPUT_SWAP_AB_XY = 0,  // swap A/B and X/Y for all XInput devices
  parameter FORCE_ARDUINO_KEYBOARD = 0  // assume CDC + Keyboard for Arduino/SparkFun VIDs
) (
  input wire clk,    // 60MHz clock when FULL_SPEED=1, otherwise 12MHz
  input wire reset,  // reset
  input wire cs,     // chip select

  // key_*, mouse_*, game_* valid depending on typ
  output reg  [1:0] typ,    // device type. 0: no device, 1: keyboard, 2: mouse, 3: gamepad
  output reg  full_report,  // pulse after full report received from device
  input wire [PORTS-1:0] connerr,      // connection or protocol error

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
//  output wire [63:0] dbg_hid_regs,    // internal regs

  input wire [PORTS-1:0] full_speed,
  
  input wire [$clog2(PORTS-1):0] port,
  input wire [PORTS-1:0] portsel,
  input wire [PORTS*4-1:0] typ_next,
  input wire       ukprdy,
  input wire       ukpstb,
  input wire       ukpstart,
  input wire [7:0] ukpdat,
  input wire [3:0] addra,
  input wire [3:0] addrb,
  input wire       save,
  input wire       load,
  output reg [7:0] load_data,
  input wire [PORTS-1:0] connected 
);

reg  [3:0] polling_interval;   // polling interval in ms
reg [15:0] report_mask;        // bit mask which allows to selectively pick bytes from report

reg [7:0] dat  [0:7];          // data in last response (up to 8 bytes, wraps-around)
// reg [7:0] regs [0:4];          // 0 (VID_L), 1 (VID_H), 2 (PID_L), 3 (PID_H), 4 (INTERFACE_CLASS), 5 (INTERFACE_SUBCLASS), 6 (INTERFACE_PROTOCOL), 7 (UNUSED)
reg [3:0] rcvct;
reg [2:0] dat_idx;
reg [1:0] crc_tail;
reg       ukprdy_r;
reg [PORTS-1:0] connected_r;

reg [15:0] vidreg [PORTS-1:0];// = {regs[1], regs[0]};
reg [15:0] pidreg [PORTS-1:0];// = {regs[3], regs[2]};

// Assume standard AVR CDC + Keyboard firmware for Arduino/SparkFun VIDs.
// HID uses IN endpoint 4 and report ID 2 followed by an eight-byte key report.
// The captured CDC IAD bytes distinguish this layout from Caterina's 02/02/01.
// Sample before endpoint loads, which follow descriptor saving and recovery.

// (Now done in software)

wire arduino_keyboard = typ_next[port*4+3];
wire x_input = typ_next[port*4+2];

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
        4'd0 : vidreg[port][7:0] <= seldat;
        4'd1 : vidreg[port][15:8] <= seldat;
        4'd2 : pidreg[port][7:0] <= seldat;
        4'd3 : pidreg[port][15:8] <= seldat;
        4'd4 : tmp <= seldat;
        default : ;
      endcase
    end 
  end
end

wire [15:0] vid = vidreg[port];
wire [15:0] pid = pidreg[port];

always @(posedge clk) begin
  case (addra)
    4'd0 : load_data <= vid[7:0];
    4'd1 : load_data <= vid[15:8];
    4'd2 : load_data <= pid[7:0];
    4'd3 : load_data <= pid[15:8];
    4'd4 : load_data <= tmp;
    4'd12: load_data <= x_input ? 8'b1 : 8'b0;
    4'd13: load_data <= {4'b0, polling_interval};
    default: load_data <= 8'bxxxxxxxx;
  endcase
end


// FIXME - use one set of dat registers for all ports.
integer j;

// handle ukp data from packets
always @(posedge clk) begin
  if (reset || connerr[port]) begin
    ukprdy_r    <= 0;
    connected_r <= 0;
    typ         <= 0;
    rcvct       <= 0;
    dat_idx     <= 0;
    crc_tail    <= 0;

  end else if (ukpstart) begin
    rcvct       <= 0;  // mark start of read transaction
    dat_idx     <= 0;
    crc_tail    <= 0;
    full_report <= 1'b0;

  end else if (ukprdy) begin
    ukprdy_r    <= ukprdy;
    full_report <= 1'b0;

    if (ukpstb) begin
      rcvct <= rcvct + 1;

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

      if (connected[port]) begin  // change typ after a first valid report
        typ         <= typ_next[port*4+1:port*4];
        full_report <= 1'b1;
      end
    end
  end

  // send empty report on connection state change
  if (reset || connerr[port] || (!connected[port] && connected_r[port])) begin
    for (j = 0; j < 8; j = j + 1)
      dat[j] <= 8'b0;
    typ         <= typ_next[port*4+1:port*4];
    full_report <= connerr[port] | (!connected[port] && connected_r[port]);
  end
end

// classify by INTERFACE_CLASS, INTERFACE_SUBCLASS, INTERFACE_PROTOCOL
reg x_input_i;


// set in_payload and out_payload payload depending on VID, PID
// ref: https://rayslogic.com/Propeller/USB.htm#USB%20Token
`ifdef COMMENTOUT
always @(*) begin
  casez ({vid, pid})
    {16'h2dc8, 16'h301c},
    {16'h2dc8, 16'h310a}: begin
      in_payload[0] = 8'h01;   // IN endpoint 4 (01 ba)
      in_payload[1] = 8'hba;

      out_payload[0] = 8'h81;  // OUT endpoint 5 (81 0a)
      out_payload[1] = 8'h0a;
    end  // 8BitDo Ultimate 2C
    default: begin
      in_payload[0] = arduino_keyboard ? 8'h01 : 8'h81;  // IN endpoint 4 or default 1
      in_payload[1] = arduino_keyboard ? 8'hba : 8'h58;

      out_payload[0] = 8'h01;  // OUT endpoint 2 (01 c1) - default
      out_payload[1] = 8'hc1;
    end
  endcase
end
`endif

// set report_mask
always @(posedge clk) begin
  if (!connected[port] || reset) begin  // Wrap-around when enumeration didn't finish
      report_mask <= 16'b1111111111111111;
  end else if (arduino_keyboard) begin
    report_mask <= 16'b0000000111111110;  // skip report ID; pack modifiers/reserved/six keys

  end else begin
    casez ({typ_next, x_input, vid, pid})
      {2'b11, 1'b0, 16'h2dc8, 16'h9020}: begin  // 8BitDo Micro in D-Input mode
        report_mask <= 16'b0000001100000010;
      end
      {2'b11, 1'b1, 16'hzzzz, 16'hzzzz}: begin  // X-Input
        report_mask <= 16'b0000001010111101;
      end
      default: begin                            // By default assume only 8 bytes in HID report
        report_mask <= 16'b0000000011111111;
      end
    endcase
  end
end

// set polling interval depending on typ_next, full_speed, x_input, VID, PID
always @(posedge clk) begin
  casez ({typ_next, full_speed[port], x_input, vid, pid})
    {2'bzz, 1'b0, 1'bz, 16'hzzzz, 16'hzzzz}: begin
      polling_interval <= 4'd10;  // 10ms for low-speed devices
    end
    {2'b10, 1'b1, 1'b0, 16'hzzzz, 16'hzzzz}: begin
      polling_interval <= 4'd2;   // 2ms for full-speed mouse
    end
    {2'b01, 1'b1, 1'b0, 16'hzzzz, 16'hzzzz}: begin
      polling_interval <= 4'd1;   // 1ms for full-speed keyboard
    end
    {2'b11, 1'b1, 1'bz, 16'h2dc8, 16'hzzzz}: begin
      polling_interval <= 4'd2;   // 2ms for 8BitDo
    end
    {2'b11, 1'b1, 1'b1, 16'hzzzz, 16'hzzzz}: begin
      polling_interval <= 4'd4;   // 4ms for other Xbox-compatible controllers
    end
    default: begin
      polling_interval <= 4'd8;   // 8ms by default
    end
  endcase
end

// module outputs
reg [2:0] hat;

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
    casez ({x_input, vid, pid})
      {1'b0, 16'h2dc8, 16'h9020}: begin  // 8BitDo Micro in D-Input mode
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
      {1'b0, 16'h2dc8, 16'hzzzz}: begin  // 8BitDo, assume generic D-Input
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
      {1'b1, 16'hzzzz, 16'hzzzz}: begin  // Xbox 360 - compatible (X-Input)
        if (dat[0] == 8'h00) begin  // valid pad data
          if (XINPUT_SWAP_AB_XY)
            {game_x, game_y, game_a, game_b} = dat[2][7:4];  // swap X/Y and A/B
          else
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
      {1'b0, 16'h0738, 16'h2217}: begin  // SpeedLink COMPETITION PRO Extra
        {game_y, game_x, game_b, game_a} = {dat[0][2], dat[0][0], dat[0][3], dat[0][1]};

        {game_l, game_r} = {dat[1][7:6] == 2'b00, dat[1][7:6] == 2'b11};
        {game_u, game_d} = {dat[2][7:6] == 2'b00, dat[2][7:6] == 2'b11};
      end
      default: begin
        // A typical report layout:
        // - d[3] is X axis (0: left, 255: right)
        // - d[4] is Y axis
        // - d[5][7:4] is buttons YBAX
        // - d[6][5:4] is buttons START, SELECT

        {game_l, game_r} = {dat[3][7:6] == 2'b00, dat[3][7:6] == 2'b11};
        {game_u, game_d} = {dat[4][7:6] == 2'b00, dat[4][7:6] == 2'b11};

        {game_a, game_b} = {dat[5][5], dat[5][6]};
        {game_x, game_y} = {dat[5][4], dat[5][7]};

        {game_sel, game_sta} = {dat[6][4], dat[6][5]};
      end
    endcase
  end
end

endmodule

// vim:ts=2 sw=2 tw=120 et
