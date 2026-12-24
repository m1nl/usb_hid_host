`timescale 1ns / 1ps

// Drive the UKP receive interface and check the public report and port outputs.
module port_metadata_tb #(
    parameter SWAP_AB_XY = 0
);
  reg               clk = 0;
  reg               reset = 1;
  reg               selected_port = 0;
  reg         [1:0] connected = 0;
  reg         [1:0] connection_error = 0;
  reg         [5:0] report_type = 0;
  reg               packet_start = 0;
  reg               packet_valid = 0;
  reg         [7:0] report_byte = 0;

  wire        [1:0] typ;
  wire              full_report;
  wire              report_port;
  wire        [1:0] port_connected;
  wire        [7:0] key_0;
  wire        [2:0] mouse_btn;
  wire signed [7:0] mouse_dx;
  wire signed [7:0] mouse_dy;
  wire        [1:0] game_a;
  wire        [1:0] game_b;
  wire        [1:0] game_x;
  wire        [1:0] game_y;
  wire        [7:0] game_extra;

  always #5 clk = ~clk;

`ifdef ALTERNATE_ROM
  localparam [7:0] ROM_FIRST_BYTE = 8'hc3;
`else
  localparam [7:0] ROM_FIRST_BYTE = 8'h5a;
`endif
  usb_hid_host #(
`ifdef ALTERNATE_ROM
      .MEMORY_FILE("other/ukp.mem"),
`endif
      .SWAP_AB_XY (SWAP_AB_XY)
  ) dut (
      .clk           (clk),
      .reset         (reset),
      .usb_dm_i      (2'b00),
      .usb_dp_i      (2'b00),
      .typ           (typ),
      .full_report   (full_report),
      .report_port   (report_port),
      .port_connected(port_connected),
      .key_0         (key_0),
      .mouse_btn     (mouse_btn),
      .mouse_dx      (mouse_dx),
      .mouse_dy      (mouse_dy),
      .game_a        (game_a),
      .game_b        (game_b),
      .game_x        (game_x),
      .game_y        (game_y),
      .game_extra    (game_extra)
  );

  task automatic expect_report(input expected_port, input [1:0] expected_type);
    wait (full_report === 1'b1);
    @(negedge clk);
    if ({report_port, typ} !== {expected_port, expected_type})
      $fatal(
          1, "Report tag was port %b type %b, expected port %b type %b", report_port, typ, expected_port, expected_type
      );
  endtask

  task automatic send_report(input source_port, input [2:0] kind, input [79:0] payload, input integer count);
    selected_port                 = source_port;
    report_type[3*source_port+:3] = kind;
    packet_start                  = 1;
    @(negedge clk);
    packet_start = 0;
    packet_valid = 1;
    for (integer index = 0; index < count; index = index + 1) begin
      report_byte = payload[8*index+:8];
      @(negedge clk);
    end
    report_byte = 8'hff;
    repeat (2) @(negedge clk);
    packet_valid = 0;
    expect_report(source_port, kind[1:0]);
    @(negedge clk);
  endtask

  task save_config(input reg [2:0] address, input reg [7:0] value);
    force dut.addra = address;
    force dut.save_w = value;
    force dut.save = 1'b1;
    @(negedge clk);
    release dut.save;
    release dut.addra;
    release dut.save_w;
  endtask

  initial begin
    force dut.rom_addr = 0;
    force dut.rom_en = 1;
    force dut.port = selected_port;
    force dut.connected = connected;
    force dut.connerr = connection_error;
    force dut.typ_next = report_type;
    force dut.ukpstart = packet_start;
    force dut.ukprdy = packet_valid;
    force dut.ukpstb = packet_valid;
    force dut.ukpdat = report_byte;

    repeat (4) @(negedge clk);
    if (dut.rom_dout !== ROM_FIRST_BYTE) $fatal(1, "Incorrect ROM file");
    if ({full_report, report_port, port_connected} !== 4'b0000) $fatal(1, "Incorrect reset state");
    reset     = 0;
    connected = 2'b10;
    repeat (2) @(negedge clk);
    if (port_connected !== 2'b10) $fatal(1, "Incorrect connection bits");

    send_report(1, 3'd1, 80'h00000000000000040002, 8);
    if (key_0 !== 8'd4) $fatal(1, "Incorrect keyboard report");
    send_report(1, 3'd2, 80'h00000000000000fe0601, 3);
    if ({mouse_btn, mouse_dx, mouse_dy, key_0} !== {3'd1, 8'd6, 8'hfe, 8'd4})
      $fatal(1, "Incorrect mouse report or lost held key");

    // Both releases belong to port 1 even as the sequencer visits port 0.
    selected_port = 0;
    connected     = 0;
    expect_report(1, 2'd1);
    if ({key_0, mouse_btn} !== {8'd0, 3'd1}) $fatal(1, "Incorrect keyboard release");
    wait (!full_report);
    expect_report(1, 2'd2);
    if ({mouse_btn, mouse_dx, mouse_dy} !== 19'd0) $fatal(1, "Incorrect mouse release");
    @(negedge clk);

    connected = 2'b11;
    send_report(1, 3'd1, 80'h00000000000000040002, 8);
    send_report(0, 3'd2, 80'h00000000000000fe0601, 3);
    selected_port = 1;
    connected     = 2'b10;
    expect_report(0, 2'd2);
    if ({key_0, mouse_btn} !== {8'd4, 3'd0}) $fatal(1, "Mouse unplug altered the other port's keyboard");
    @(negedge clk);

    connected     = 2'b11;
    // Generic A+X and Z+C on port 1. The swap flag only affects the face pairs.
    selected_port = 1;
    save_config(5, 0);
    save_config(6, 8'hff);
    save_config(7, 0);
    send_report(1, 3'd3, 80'h0000_00_03_cf_7f7f_7f7f01, 8);
    if ({game_a[1], game_b[1], game_x[1], game_y[1]} !== (SWAP_AB_XY ? 4'b0101 : 4'b1010))
      $fatal(1, "Incorrect generic face buttons with SWAP_AB_XY=%0d", SWAP_AB_XY);
    if (game_extra !== 8'ha0) $fatal(1, "Incorrect generic extra buttons");

    selected_port = 0;
    save_config(5, 3);
    save_config(6, 8'hbd);
    save_config(7, 8'h02);
    selected_port = 1;
    save_config(5, 1);
    save_config(6, 8'h02);
    save_config(7, 8'h03);
    // X-Input A+Y on port 0 and 8BitDo Micro B+X on port 1.
    send_report(0, 3'd7, 80'h00_00_00_00_01_01_93_01_00_00, 10);
    send_report(1, 3'd3, 80'h03_ca_00_00_00_00_00_00_0f_00, 10);
    if ({game_a, game_b, game_x, game_y} !== (SWAP_AB_XY ? 8'b10_01_01_10 : 8'b01_10_10_01))
      $fatal(1, "Incorrect face buttons with SWAP_AB_XY=%0d", SWAP_AB_XY);
    if ({port_connected, game_extra} !== {2'b11, 8'hff}) $fatal(1, "Gamepad states were not independent");

    connected = 2'b01;
    repeat (2) @(negedge clk);
    if ({game_a, game_b, game_x, game_y} !== (SWAP_AB_XY ? 8'b00_01_01_00 : 8'b01_00_00_01))
      $fatal(1, "Port 1 unplug altered port 0 buttons or left port 1 buttons pressed");
    if ({port_connected, game_extra} !== {2'b01, 8'h0f})
      $fatal(1, "Port 1 unplug did not clear just its own gamepad state");
    connection_error = 2'b01;
    repeat (2) @(negedge clk);
    if ({port_connected, game_a, game_b, game_x, game_y, game_extra} !== 18'd0)
      $fatal(1, "Port 0 error did not clear its gamepad state");

    $display("PASS report ports, connection bits, gamepads and ROM file");
    $finish;
  end

  initial begin
    #10000;
    $fatal(1, "Port metadata test timed out");
  end
endmodule

// @formatter: verible
