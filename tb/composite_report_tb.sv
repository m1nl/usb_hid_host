`timescale 1ns / 1ps

// Drive the receive interface to exercise the real report decoder and outputs.
module composite_report_tb;
  reg               clk = 0;
  reg               reset = 1;
  reg         [1:0] link = 0;
  reg               selected_port = 0;
  reg         [5:0] report_type = 0;
  reg               packet_start = 0;
  reg               packet_valid = 0;
  reg               byte_valid = 0;
  reg         [7:0] report_byte = 0;
  wire        [1:0] typ;
  wire              full_report;
  wire        [7:0] key_modifiers;
  wire        [7:0] key_0;
  wire        [2:0] mouse_btn;
  wire signed [7:0] mouse_dx;
  wire signed [7:0] mouse_dy;
  integer           i;

  always #5 clk = ~clk;

  usb_hid_host dut (
      .clk           (clk),
      .reset         (reset),
      .usb_dp_i      (2'b01),
      .usb_dm_i      (2'b00),
      .usb_dp_o      (),
      .usb_dm_o      (),
      .usb_oe        (),
      .typ           (typ),
      .full_report   (full_report),
      .connerr       (),
      .key_modifiers (key_modifiers),
      .key_0         (key_0),
      .key_1         (),
      .key_2         (),
      .key_3         (),
      .key_4         (),
      .key_5         (),
      .mouse_btn     (mouse_btn),
      .mouse_dx      (mouse_dx),
      .mouse_dy      (mouse_dy),
      .game_l        (),
      .game_r        (),
      .game_u        (),
      .game_d        (),
      .game_a        (),
      .game_b        (),
      .game_x        (),
      .game_y        (),
      .game_sel      (),
      .game_sta      (),
      .game_extra    (),
      .dbg_hid_report()
  );

  task automatic send_report(input [1:0] kind, input [63:0] payload, input integer count);
    report_type                     = 0;
    report_type[3*selected_port+:3] = {1'b0, kind};
    packet_start                    = 1;
    @(negedge clk);
    packet_start = 0;
    packet_valid = 1;
    byte_valid   = 1;
    for (i = 0; i < count; i = i + 1) begin
      report_byte = payload[i*8+:8];
      @(negedge clk);
    end
    // Short mouse reports can strobe both trailing CRC bytes.
    report_byte = 8'hff;
    repeat (2) @(negedge clk);
    packet_valid = 0;
    byte_valid   = 0;
    wait (full_report);
    @(negedge clk);
    if (typ != kind) $fatal(1, "Wrong type for report");
    @(negedge clk);
  endtask

  initial begin
    force dut.port = selected_port;
    force dut.connected = link;
    force dut.connerr = 0;
    force dut.typ_next = report_type;
    force dut.ukpstart = packet_start;
    force dut.ukprdy = packet_valid;
    force dut.ukpstb = byte_valid;
    force dut.ukpdat = report_byte;
    repeat (4) @(negedge clk);
    reset = 0;
    link  = 1;
    repeat (4) @(negedge clk);

    send_report(1, 64'h0000000000040002, 8);
    if (key_modifiers != 2 || key_0 != 4) $fatal(1, "Wrong keyboard report");
    send_report(2, 64'h0000000000fe0601, 3);
    if (mouse_btn != 1 || mouse_dx != 6 || mouse_dy != -2 || key_0 != 4)
      $fatal(1, "Wrong mouse report or lost held key");

    link = 0;
    wait (full_report);
    @(negedge clk);
    if (typ != 1 || key_modifiers != 0 || key_0 != 0 || mouse_btn != 1) $fatal(1, "Missing keyboard release");
    wait (!full_report);
    wait (full_report);
    @(negedge clk);
    if (typ != 2 || mouse_btn != 0 || mouse_dx != 0 || mouse_dy != 0) $fatal(1, "Missing mouse release");
    // Disconnecting the mouse port must preserve a key held on the other port.
    link = 3;
    repeat (2) @(negedge clk);
    selected_port = 1;
    send_report(1, 64'h0000000000040002, 8);
    selected_port = 0;
    send_report(2, 64'h0000000000fe0601, 3);
    link = 2;
    wait (full_report);
    @(negedge clk);
    if (typ != 2 || mouse_btn != 0 || key_modifiers != 2 || key_0 != 4)
      $fatal(1, "Disconnect cleared another port's keyboard");
    $display("PASS composite keyboard and mouse release");
    $finish;
  end

  initial begin
    #10000;
    $fatal(1, "Composite report test timed out");
  end
endmodule

// @formatter: verible
