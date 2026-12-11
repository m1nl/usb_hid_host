`default_nettype none
`timescale 1ns / 1ps
module usb_hid_host_tb_top (
  input wire clk,
  input wire reset,
  input wire usb_dp_i,
  input wire usb_dm_i,
  output wire usb_dp_o,
  output wire usb_dm_o,
  output wire usb_oe,

  output wire full_report,
  output wire [1:0] typ,
  output wire report_port,
  output wire [1:0] connerr,
  output wire [1:0] port_connected,
  output wire [7:0] key_modifiers,
  output wire [7:0] key_0,
  output wire [63:0] dbg_hid_report
);

wire [1:0] host_dp;
wire [1:0] host_dm;
wire [1:0] host_oe;

// Port 0 has the synthetic full-speed keyboard. Port 1 is disconnected.
assign usb_dp_o = host_dp[0];
assign usb_dm_o = host_dm[0];
assign usb_oe   = host_oe[0];

usb_hid_host #(
  .PORTS(2),
  .FULL_SPEED(1)
) usb_hid_host_inst (
  .clk(clk),
  .reset(reset),
  .usb_dp_i({1'b0, usb_oe ? usb_dp_o : usb_dp_i}),
  .usb_dm_i({1'b0, usb_oe ? usb_dm_o : usb_dm_i}),
  .usb_dp_o(host_dp),
  .usb_dm_o(host_dm),
  .usb_oe(host_oe),
  .full_report(full_report),
  .typ(typ),
  .report_port(report_port),
  .connerr(connerr),
  .port_connected(port_connected),
  .key_modifiers(key_modifiers),
  .key_0(key_0),
  .key_1(),
  .key_2(),
  .key_3(),
  .key_4(),
  .key_5(),
  .mouse_btn(),
  .mouse_dx(),
  .mouse_dy(),
  .game_l(),
  .game_r(),
  .game_u(),
  .game_d(),
  .game_a(),
  .game_b(),
  .game_x(),
  .game_y(),
  .game_sel(),
  .game_sta(),
  .game_extra(),
  .dbg_hid_report(dbg_hid_report),
  .rom_b_addr(11'b0),
  .rom_b_din(8'b0),
  .rom_b_dout(),
  .rom_b_en(1'b0),
  .rom_b_we(1'b0),
  .rom_b_clk(1'b0)
);

endmodule
`default_nettype wire
