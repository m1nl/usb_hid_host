`timescale 1ns / 1ps

module dual_rom_patch_tb;
  reg clk = 0;
  reg port_b_clk = 0;
  always #5 clk = ~clk;
  always #7 port_b_clk = ~port_b_clk;

  reg         reset = 1;
  reg  [10:0] address = 0;
  reg  [ 7:0] data_in = 0;
  reg         enable = 0;
  reg         write_enable = 0;
  wire [ 7:0] data_out;
  reg  [ 7:0] initial_first;
  reg  [ 7:0] initial_second;

  usb_hid_host #(
      .DUAL_ROM(1)
  ) dut (
      .clk       (clk),
      .reset     (reset),
      .usb_dp_i  (2'b00),
      .usb_dm_i  (2'b00),
      .rom_b_addr(address),
      .rom_b_din (data_in),
      .rom_b_dout(data_out),
      .rom_b_en  (enable),
      .rom_b_we  (write_enable),
      .rom_b_clk (port_b_clk)
  );

  always @(negedge clk) if (reset && dut.usb_oe !== 2'b00) $fatal(1, "USB lane driven during ROM patch");

  task automatic patch_byte(input reg [10:0] target, input reg [7:0] value);
    address      = target;
    data_in      = value;
    enable       = 1;
    write_enable = 1;
    @(negedge port_b_clk);
    write_enable = 0;
    @(negedge port_b_clk);
    if (data_out !== value) $fatal(1, "Readback at %h: expected %h, got %h", target, value, data_out);
  endtask

  initial begin
    @(negedge port_b_clk);
    enable = 1;
    @(negedge port_b_clk);
    initial_first = data_out;
    address       = 11'h001;
    @(negedge port_b_clk);
    initial_second = data_out;
    if ($isunknown(initial_first) || $isunknown(initial_second)) $fatal(1, "Port B did not read the initial image");
    address = 11'h000;
    @(negedge port_b_clk);

    // With the port disabled, a write request leaves both memory and read data alone.
    enable       = 0;
    write_enable = 1;
    address      = 11'h001;
    data_in      = ~initial_second;
    @(negedge port_b_clk);
    if (data_out !== initial_first) $fatal(1, "Disabled read did not hold the output");
    enable       = 1;
    write_enable = 0;
    @(negedge port_b_clk);
    if (data_out !== initial_second) $fatal(1, "Disabled write modified the initial image");

    // Redirect UKP to a routine above address 1023 that sets the type and loops.
    patch_byte(11'h400, 8'h31);  // SETTYPE
    patch_byte(11'h401, 8'h01);  // Keyboard
    patch_byte(11'h402, 8'h79);  // BJMP
    patch_byte(11'h403, 8'h80);  // Target 0x400

    address      = 11'h000;
    data_in      = 8'h79;
    write_enable = 1;
    @(negedge port_b_clk);
    if (data_out !== 8'h80) $fatal(1, "Port B did not hold the read output on write");
    patch_byte(11'h001, 8'h80);  // Target 0x400

    address = 11'h000;
    @(negedge clk);
    reset = 0;
    repeat (30) @(negedge clk);
    if (dut.typ_next[2:0] !== 3'd1) $fatal(1, "UKP did not execute the patched firmware");
    if (data_out !== 8'h79) $fatal(1, "Port B readback failed while UKP was running");

    // Core reset restarts UKP without reinitializing the writable memory.
    reset = 1;
    repeat (3) @(negedge clk);
    reset = 0;
    repeat (30) @(negedge clk);
    if (dut.typ_next[2:0] !== 3'd1) $fatal(1, "Patched firmware did not survive core reset");
    $display("PASS dual ROM readback and execution of patched microcode");
    $finish;
  end
endmodule

// @formatter: verible
