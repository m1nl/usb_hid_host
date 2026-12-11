// ---------------------------------------------------------------------------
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

`timescale 1ns / 1ps
`default_nettype none
module usb_hid_host_dual #(
  parameter FULL_SPEED = 1,
  parameter MOUSE_SUPPORT = 0,
  parameter DEBUG = 1,  // 0: off, 1: port 0, 2: port 1
  parameter DEBUG_MODE = 0,  // 0: HID reports, 1: connection status, 2: USB line transitions
  parameter XINPUT_SWAP_AB_XY = 1
) (
  input wire clk,
  input wire reset,

  input wire usb_clk,

  input  wire [1:0] usb_dm_i,
  input  wire [1:0] usb_dp_i,
  output wire [1:0] usb_dm_o,
  output wire [1:0] usb_dp_o,
  output wire [1:0] usb_oe,

  output wire connerr_0,
  output wire connerr_1,

  output wire game_l_0,
  output wire game_r_0,
  output wire game_u_0,
  output wire game_d_0,
  output wire game_a_0,
  output wire game_b_0,
  output wire game_x_0,
  output wire game_y_0,
  output wire game_sel_0,
  output wire game_sta_0,

  output wire game_l_1,
  output wire game_r_1,
  output wire game_u_1,
  output wire game_d_1,
  output wire game_a_1,
  output wire game_b_1,
  output wire game_x_1,
  output wire game_y_1,
  output wire game_sel_1,
  output wire game_sta_1,

  output reg        key_report,
  output reg  [7:0] key_modifiers,
  output reg  [7:0] key_0,
  output reg  [7:0] key_1,
  output reg  [7:0] key_2,
  output reg  [7:0] key_3,

  output reg               mouse_report,
  output reg         [2:0] mouse_btn,
  output reg  signed [7:0] mouse_dx,
  output reg  signed [7:0] mouse_dy,

  output wire        hid_debug_valid,
  output wire [63:0] hid_debug
);

wire usb_reset;

util_reset_sync util_reset_sync_0 (
  .rst(reset),
  .clk(usb_clk),
  .out(usb_reset)
);

wire [1:0] connerr;
wire [1:0] port_connected;
wire [1:0] typ;
wire full_report;
wire report_port;
wire [63:0] hid_report;
wire [1:0] game_l, game_r, game_u, game_d;
wire [1:0] game_a, game_b, game_x, game_y, game_sel, game_sta;
wire [7:0] key_modifiers_usb, key_0_usb, key_1_usb, key_2_usb, key_3_usb;
wire [2:0] mouse_btn_usb;
wire signed [7:0] mouse_dx_usb, mouse_dy_usb;

usb_hid_host #(
  .PORTS(2),
  .FULL_SPEED(FULL_SPEED),
  .MOUSE_SUPPORT(MOUSE_SUPPORT),
  .XINPUT_SWAP_AB_XY(XINPUT_SWAP_AB_XY)
) host (
  .clk(usb_clk),
  .reset(usb_reset),
  .usb_dm_i(usb_dm_i),
  .usb_dp_i(usb_dp_i),
  .usb_dm_o(usb_dm_o),
  .usb_dp_o(usb_dp_o),
  .usb_oe(usb_oe),
  .connerr(connerr),
  .port_connected(port_connected),
  .typ(typ),
  .full_report(full_report),
  .report_port(report_port),
  .dbg_hid_report(hid_report),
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
  .game_extra(),
  .key_modifiers(key_modifiers_usb),
  .key_0(key_0_usb),
  .key_1(key_1_usb),
  .key_2(key_2_usb),
  .key_3(key_3_usb),
  .key_4(),
  .key_5(),
  .mouse_btn(mouse_btn_usb),
  .mouse_dx(mouse_dx_usb),
  .mouse_dy(mouse_dy_usb),
  .rom_b_addr(11'b0),
  .rom_b_din(8'b0),
  .rom_b_dout(),
  .rom_b_en(1'b0),
  .rom_b_we(1'b0),
  .rom_b_clk(1'b0)
);

wire [1:0] connerr_clk;
assign {connerr_1, connerr_0} = connerr_clk;

genvar port_index;
generate
  for (port_index = 0; port_index < 2; port_index = port_index + 1) begin : connerr_cdc
    xpm_cdc_pulse #(
      .RST_USED(1)
    ) pulse (
      .src_clk(usb_clk),
      .src_rst(usb_reset),
      .dest_clk(clk),
      .dest_rst(reset),
      .src_pulse(connerr[port_index]),
      .dest_pulse(connerr_clk[port_index])
    );
  end
endgenerate

xpm_cdc_array_single #(
  .WIDTH(20)
) gamepad_cdc (
  .src_clk(usb_clk),
  .dest_clk(clk),
  .src_in({game_l, game_r, game_u, game_d, game_a, game_b, game_x, game_y, game_sel, game_sta}),
  .dest_out({game_l_1, game_l_0, game_r_1, game_r_0, game_u_1, game_u_0, game_d_1, game_d_0,
    game_a_1, game_a_0, game_b_1, game_b_0, game_x_1, game_x_0, game_y_1, game_y_0,
    game_sel_1, game_sel_0, game_sta_1, game_sta_0})
);

// Queue complete keyboard and mouse events together to keep payloads coherent
// across the clock boundary. The leading bit identifies the report format.
wire report_is_mouse = MOUSE_SUPPORT && typ == 2'd2;
wire [39:0] keyboard_payload = {key_modifiers_usb, key_0_usb, key_1_usb, key_2_usb, key_3_usb};
wire [18:0] mouse_payload = {mouse_btn_usb, mouse_dx_usb, mouse_dy_usb};
wire [40:0] report_in = {report_is_mouse, report_is_mouse ? {21'b0, mouse_payload} : keyboard_payload};
wire [40:0] report_out;
wire report_full, report_empty, report_wr_busy, report_rd_busy;
reg initial_report;
wire report_wr = full_report && (typ == 2'd1 || report_is_mouse) &&
                 !report_full && !report_wr_busy && !usb_reset;
wire report_rd = !report_empty && !report_rd_busy && !reset && !initial_report && !key_report && !mouse_report;

xpm_fifo_async #(
  .RELATED_CLOCKS(0),
  .FIFO_WRITE_DEPTH(16),
  .WRITE_DATA_WIDTH(41),
  .READ_DATA_WIDTH(41),
  .READ_MODE("fwft"),
  .FIFO_READ_LATENCY(0),
  .USE_ADV_FEATURES("0000")
) report_fifo (
  .rst(usb_reset),
  .wr_clk(usb_clk),
  .rd_clk(clk),
  .wr_en(report_wr),
  .rd_en(report_rd),
  .din(report_in),
  .dout(report_out),
  .wr_rst_busy(report_wr_busy),
  .rd_rst_busy(report_rd_busy),
  .full(report_full),
  .empty(report_empty),
  .sleep(1'b0),
  .injectsbiterr(1'b0),
  .injectdbiterr(1'b0)
);

// Retain the initial clear report for consumers of the legacy interface.
always @(posedge clk) begin
  if (reset) begin
    initial_report <= 1'b1;
    key_report <= 1'b0;
    mouse_report <= 1'b0;
    {key_modifiers, key_0, key_1, key_2, key_3} <= 40'b0;
    {mouse_btn, mouse_dx, mouse_dy} <= 19'b0;
  end else begin
    initial_report <= 1'b0;
    key_report <= initial_report || (report_rd && !report_out[40]);
    mouse_report <= MOUSE_SUPPORT && (initial_report || (report_rd && report_out[40]));
    if (report_rd && !report_out[40])
      {key_modifiers, key_0, key_1, key_2, key_3} <= report_out[39:0];
    if (MOUSE_SUPPORT && report_rd && report_out[40])
      {mouse_btn, mouse_dx, mouse_dy} <= report_out[18:0];
  end
end

generate
  if (DEBUG == 1 || DEBUG == 2) begin : debug
    localparam DEBUG_PORT = DEBUG == 2;
    wire [63:0] debug_data;
    wire debug_sample;

    if (DEBUG_MODE == 0) begin : reports
      assign debug_data = hid_report;
      assign debug_sample = full_report && report_port == DEBUG_PORT && port_connected[DEBUG_PORT];
    end else if (DEBUG_MODE == 1) begin : status
      wire [1:0] port_status = {port_connected[DEBUG_PORT], connerr[DEBUG_PORT]};
      reg [1:0] previous_status;
      always @(posedge usb_clk)
        previous_status <= usb_reset ? 2'b0 : port_status;

      assign debug_data = {60'b0, port_connected, connerr};
      assign debug_sample = port_status != previous_status;
    end else begin : lines
      wire [4:0] port_lines = {usb_dm_i[DEBUG_PORT], usb_dp_i[DEBUG_PORT], usb_dm_o[DEBUG_PORT],
        usb_dp_o[DEBUG_PORT], usb_oe[DEBUG_PORT]};
      reg [4:0] previous_lines;
      always @(posedge usb_clk)
        previous_lines <= port_lines;

      assign debug_data = {38'b0, typ, usb_dm_i, 2'b0, usb_dp_i, 2'b0, usb_dm_o, 2'b0, usb_dp_o, 8'b0, usb_oe};
      assign debug_sample = port_lines != previous_lines;
    end

    wire debug_full, debug_empty, debug_wr_busy, debug_rd_busy;

    xpm_fifo_async #(
      .RELATED_CLOCKS(0),
      .FIFO_WRITE_DEPTH(16),
      .WRITE_DATA_WIDTH(64),
      .READ_DATA_WIDTH(64),
      .USE_ADV_FEATURES("1000")
    ) debug_fifo (
      .rst(usb_reset),
      .wr_clk(usb_clk),
      .rd_clk(clk),
      .wr_en(debug_sample && !debug_full && !debug_wr_busy && !usb_reset),
      .rd_en(!debug_empty && !debug_rd_busy && !reset),
      .din(debug_data),
      .dout(hid_debug),
      .data_valid(hid_debug_valid),
      .wr_rst_busy(debug_wr_busy),
      .rd_rst_busy(debug_rd_busy),
      .full(debug_full),
      .empty(debug_empty),
      .sleep(1'b0),
      .injectsbiterr(1'b0),
      .injectdbiterr(1'b0)
    );
  end else begin : no_debug
    assign hid_debug = 64'b0;
    assign hid_debug_valid = 1'b0;
  end
endgenerate

endmodule
`default_nettype wire
// vim:ts=2 sw=2 tw=120 et
