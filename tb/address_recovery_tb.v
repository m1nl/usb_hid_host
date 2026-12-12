`timescale 1ns/1ps

// Exercise SET_ADDRESS recovery with the production frame timer at several
// phases. Run with: python3 tb/test_control_read_status.py
module test;
  parameter FULL_SPEED = 1;
  parameter ENTRY = 0;
  localparam PORTS = 2;
  localparam FRAME_CYCLES = (FULL_SPEED ? 60000 : 12000) / PORTS;
  localparam S_OPCODE = 0, S_TX2 = 10;

  reg clk = 0, reset = 1;
  always #(FULL_SPEED ? 8.333333 : 41.666667) clk = ~clk;
  wire [10:0] addr;
  wire [7:0] inst;
  wire en;
  integer phase;
  wire peer = phase != 0;
  // Also exercise both mixed-speed arrangements at 60 MHz.
  wire [1:0] speeds = phase == 3 ? 2'b01 : phase == 4 ? 2'b10 : {2{FULL_SPEED != 0}};
  wire [1:0] attached = {peer, 1'b1};
  integer cycles, last_bit;
  integer last_eop [0:1];
  integer idle_packets [0:1];

  ukp #(.PORTS(PORTS), .FULL_SPEED(FULL_SPEED)) dut (
    .clk(clk), .reset(reset),
    .usb_dp_i(attached & speeds), .usb_dm_i(attached & ~speeds),
    .load_data(8'b0), .rom_addr(addr), .rom_dout(inst), .rom_en(en)
  );
  usb_hid_host_rom rom (
    .clk(clk), .addr(addr), .dout(inst), .en(en)
  );

  integer prevstate = 0, nbytes = 0;
  reg [31:0] bytes;
  real started;

  initial begin
    for (phase = 0; phase < (FULL_SPEED ? 5 : 3); phase = phase + 1) begin
      reset = 1;
      repeat (10) @(negedge clk);
      // Entry follows completion of the status ACK. No accelerated timing.
      reset = 0;
      dut.connected[1] = peer;
      dut.ug = 0;  // the ACK has already released the bus
      dut.full_speed = speeds;
      dut.up = speeds;
      dut.um = ~dut.up;
      dut.pc = ENTRY;
      dut.state = S_OPCODE;
      dut.interval = phase == 0 ? 1 :
                     phase == 1 ? FRAME_CYCLES / 2 : FRAME_CYCLES - 20;
      rom.dout = rom.mem[ENTRY];
      prevstate = 0;
      nbytes = 0;
      bytes = 0;
      cycles = 0;
      last_bit = 0;
      last_eop[0] = 0;
      last_eop[1] = 0;
      idle_packets[0] = 0;
      idle_packets[1] = 0;
      started = $realtime;

      begin : recovery
        forever begin
          @(negedge clk);
          cycles = cycles + 1;
          if (dut.transmission) begin
            if (dut.insth == 3 && dut.sadr == 3) begin
              if (speeds[dut.port] && cycles - last_bit != 5)
                $fatal(1, "Stretched final SOF bit on port %d", dut.port);
              if (last_eop[dut.port] != 0 && cycles - last_eop[dut.port] != 2 * FRAME_CYCLES)
                $fatal(1, "Frame interval on port %d was %d clocks", dut.port, cycles - last_eop[dut.port]);
              last_eop[dut.port] = cycles;
            end
            last_bit = cycles;
          end
          if (dut.state == S_TX2 && prevstate != S_TX2) begin
            if (dut.insth == 6) begin  // OUTB
              bytes = (bytes << 8) | dut.sb;
              nbytes = nbytes + 1;
              // SETUP PID follows SYNC; fail as soon as SETUP begins.
              if (nbytes == 2 && dut.sb == 8'h2d) begin
                if ($realtime - started < 2000000.0)
                  $fatal(1, "SETUP too early: %0.3f ms",
                         ($realtime - started) / 1000000.0);
                if (dut.port != 0 || idle_packets[0] != 3 || idle_packets[1] != (peer ? 3 : 0))
                  $fatal(1, "Unexpected recovery traffic: %0d / %0d", idle_packets[0], idle_packets[1]);
                $display("PASS address recovery: speed=%0d phase=%0d delay=%0.3f ms",
                         FULL_SPEED, phase, ($realtime - started) / 1000000.0);
                disable recovery;
              end
            end else if (dut.insth == 3) begin  // OUT4: EOP
              if (speeds[dut.port] && (nbytes != 4 || bytes !== 32'h80a50010))
                $fatal(1, "Unexpected traffic during recovery: %h", bytes);
              if (!speeds[dut.port] && nbytes != 0)
                $fatal(1, "Unexpected data during low-speed keep-alive");
              idle_packets[dut.port] = idle_packets[dut.port] + 1;
              bytes = 0;
              nbytes = 0;
            end
          end
          prevstate = dut.state;
        end
      end
    end
    $finish;
  end

  initial begin
    #18000000;
    $fatal(1, "Address recovery test timed out");
  end
endmodule
