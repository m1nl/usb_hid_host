`timescale 1ns / 1ps

module tx_tb #(
    parameter FULL_SPEED = 1
);
  reg            clk = 0;
  reg            reset = 1;
  wire    [ 1:0] dp;
  wire    [ 1:0] dm;
  wire    [ 1:0] oe;
  wire    [10:0] rom_addr;
  wire    [ 7:0] rom_data;
  wire           rom_en;
  wire    [ 2:0] addra;
  reg     [ 7:0] device_regs              [0:15];
  integer        packet = 0;
  time           last_tick;
  integer        ones = 0;
  integer        bytes = 0;
  integer        bits = 0;
  reg     [ 7:0] byte_value;
  reg            previous_dp = FULL_SPEED;
  reg            tracking = 0;
  reg            bit_value;
  integer        target;
  integer        packets;
  integer        address;
  integer        entry;
  integer        stop_pc = -1;
  integer        recovery_start;
  integer        recovery_end;
  integer        recovery_cycles;
  reg            recovery_test;
  reg            enumerate_device;
  reg            sof_packet = 0;
  reg            device_dp = FULL_SPEED;
  reg            device_dm = !FULL_SPEED;
  reg            frame_tick = 0;
  integer        frame_ticks = 0;
  localparam BIT_CYCLES = FULL_SPEED ? 5 : 8;
  reg     [7:0] responses                                                         [0:4095];
  integer       response_address = 0;
  integer       response_ones;
  integer       response_length;

  wire    [5:0] next_type;
  wire    [7:0] hid_load_data;
  wire    [7:0] load_data = enumerate_device ? hid_load_data : device_regs[addra];
  wire    [2:0] addrb;
  wire          save;
  wire    [7:0] save_w;
  wire          load;
  wire          ukprdy;
  wire          ukpstb;
  wire          ukpstart;
  wire    [7:0] ukpdat;
  wire    [1:0] connected;
  wire    [1:0] connerr;
  wire    [1:0] full_speed;
  wire          port;

  always #5 clk = ~clk;

  always @(negedge clk) begin
    if (enumerate_device && hid_dut.full_report && hid_dut.typ == 3)
      $display(
          "GAME %b %b %b %b",
          {
            hid_dut.game_l, hid_dut.game_r, hid_dut.game_u, hid_dut.game_d
          },
          {
            hid_dut.game_a, hid_dut.game_b, hid_dut.game_x, hid_dut.game_y
          },
          {
            hid_dut.game_sel, hid_dut.game_sta
          },
          hid_dut.game_extra
      );
    if (enumerate_device && hid_dut.full_report)
      $display(
          "REPORT %0d %02x %02x %01x %02x %02x",
          hid_dut.typ,
          hid_dut.key_modifiers,
          hid_dut.key_0,
          hid_dut.mouse_btn,
          hid_dut.mouse_dx,
          hid_dut.mouse_dy
      );
  end

  ukp #(
      .PORTS(2),
      .FULL_SPEED(FULL_SPEED)
  ) dut (
      .clk       (clk),
      .reset     (reset),
      .usb_dp_i  ({1'b0, device_dp}),
      .usb_dm_i  ({1'b0, device_dm}),
      .usb_dp_o  (dp),
      .usb_dm_o  (dm),
      .usb_oe    (oe),
      .ukprdy    (ukprdy),
      .ukpstb    (ukpstb),
      .ukpstart  (ukpstart),
      .ukpdat    (ukpdat),
      .addra     (addra),
      .addrb     (addrb),
      .save      (save),
      .save_w    (save_w),
      .load      (load),
      .load_data (load_data),
      .full_speed(full_speed),
      .connected (connected),
      .connerr   (connerr),
      .busy      (),
      .rom_addr  (rom_addr),
      .rom_dout  (rom_data),
      .rom_en    (rom_en),
      .typ       (next_type),
      .port      (port)
  );

  hid hid_dut (
      .clk           (clk),
      .reset         (reset),
      .typ           (),
      .full_report   (),
      .connerr       (connerr),
      .key_modifiers (),
      .key_0         (),
      .key_1         (),
      .key_2         (),
      .key_3         (),
      .key_4         (),
      .key_5         (),
      .mouse_btn     (),
      .mouse_dx      (),
      .mouse_dy      (),
      .game_l        (),
      .game_r        (),
      .game_u        (),
      .game_d        (),
      .game_y        (),
      .game_x        (),
      .game_b        (),
      .game_a        (),
      .game_sel      (),
      .game_sta      (),
      .game_extra    (),
      .dbg_hid_report(),
      .full_speed    (full_speed),
      .port          (port),
      .typ_next      (next_type),
      .ukprdy        (ukprdy),
      .ukpstb        (ukpstb),
      .ukpstart      (ukpstart),
      .ukpdat        (ukpdat),
      .addra         (addra),
      .addrb         (addrb),
      .save          (save),
      .save_w        (save_w),
      .load          (load),
      .load_data     (hid_load_data),
      .connected     (connected)
  );

  // Accelerate the frame timer for the enumeration cases. The reset-delay
  // case uses the production frame timer, and wire bit timing is always real.
  always @(negedge clk) begin
    frame_tick  = frame_ticks == 2999;
    frame_ticks = frame_tick ? 0 : frame_ticks + 1;
  end

  task automatic send_bit(input reg value);
    if (!value) begin
      device_dp = ~device_dp;
      device_dm = ~device_dm;
    end
    repeat (BIT_CYCLES) @(negedge clk);
  endtask

  task automatic send_byte(input reg [7:0] data);
    integer bit_index;
    for (bit_index = 0; bit_index < 8; bit_index = bit_index + 1) begin
      if (response_ones == 6) begin
        send_bit(0);
        response_ones = 0;
      end
      send_bit(data[bit_index]);
      response_ones = data[bit_index] ? response_ones + 1 : 0;
    end
  endtask

  initial begin
    wait (!reset && enumerate_device);
    $readmemh("usb_responses.mem", responses);
    forever begin
      wait (dut.state == 7);  // S_RX0
      response_length  = responses[response_address];
      response_address = response_address + 1;
      if (response_length == 255) $fatal(1, "Unexpected receive at PC %h", dut.pc);
      if (response_length > 0) begin
        repeat (BIT_CYCLES * 2) @(negedge clk);
        response_ones = 0;
        send_byte(8'h80);
        repeat (response_length) begin
          send_byte(responses[response_address]);
          response_address = response_address + 1;
        end
        if (response_ones == 6) send_bit(0);
        device_dp = 0;
        device_dm = 0;
        repeat (2 * BIT_CYCLES) @(negedge clk);
        device_dp = FULL_SPEED;
        device_dm = !FULL_SPEED;
        repeat (BIT_CYCLES) @(negedge clk);
      end
      wait (dut.state != 7 && dut.state != 8);
    end
  end

  usb_hid_host_rom rom (
      .clk (clk),
      .addr(rom_addr),
      .dout(rom_data),
      .en  (rom_en)
  );

  // Check the branch destination as well as the actual transmitted packets.
  initial begin
    if ($value$plusargs("stop_pc=%h", stop_pc)) begin
      wait (!reset && dut.state == 0 && dut.pc == stop_pc);
      $display("STOP %h", dut.pc);
      $finish;
    end
  end

  initial begin
    recovery_test    = $value$plusargs("recovery_start=%h", recovery_start);
    enumerate_device = $test$plusargs("enumerate_device");
    if (recovery_test) begin
      if (!$value$plusargs("recovery_end=%h", recovery_end)) $fatal(1, "Missing recovery end");
    end else if (!$value$plusargs("packets=%d", packets)) begin
      $fatal(1, "Missing packets argument");
    end
    for (address = 0; address < 16; address = address + 1) device_regs[address] = 0;
    for (address = 0; address < 16; address = address + 1)
    if ($value$plusargs($sformatf("reg%0d=%%h", address), target)) device_regs[address] = target[7:0];
    repeat (20) @(negedge clk);
    reset = 0;
    if ($value$plusargs("entry=%h", entry)) begin
      dut.pc   = entry[10:0];
      rom.dout = rom.mem[entry];
    end
    if (enumerate_device) force dut.interval_frame = frame_tick;
    repeat (enumerate_device ? 1200000 : 4500000) @(negedge clk);
    $fatal(1, "Timed out after %0d packets at PC %h", packet, dut.pc);
  end

  initial begin
    wait (!reset && recovery_test);
    wait (dut.pc == recovery_start && dut.state == 0);
    recovery_cycles = 0;
    while (dut.pc != recovery_end || dut.state != 0) begin
      @(negedge clk);
      recovery_cycles = recovery_cycles + 1;
    end
    if (recovery_cycles < (FULL_SPEED ? 2370000 : 474000) || recovery_cycles > (FULL_SPEED ? 2406000 : 481200))
      $fatal(1, "Expected 40 ms of reset recovery, measured %0d clock cycles", recovery_cycles);
    $display("PASS reset recovery: %0d cycles", recovery_cycles);
    $finish;
  end

  always @(posedge clk) begin
    if (!reset && !recovery_test && dut.transmission) begin
      #1;
      if (dut.insth[3:0] == 3 && (!tracking || dp[0] == dm[0])) begin
        if (tracking) begin
          if ($time - last_tick != (FULL_SPEED ? 50 : 80)) $fatal(1, "Gap before EOP in packet %0d", packet);
          if (ones == 6) $fatal(1, "Missing stuffed bit before EOP in packet %0d", packet);
          if (bits != 0) $fatal(1, "Packet %0d ended on bit %0d of a byte", packet, bits);
          if (sof_packet) $write("SOF");
          $write("\n");
          if (!sof_packet) packet = packet + 1;
          bytes      = 0;
          sof_packet = 0;
          tracking   = 0;
          if (packet == packets && stop_pc < 0) $finish;
        end
        ones        = 0;
        previous_dp = FULL_SPEED;
      end else begin
        if (tracking && $time - last_tick != (FULL_SPEED ? 50 : 80))
          $fatal(1, "Gap between transmit bits in packet %0d", packet);
        last_tick   = $time;
        tracking    = 1;
        bit_value   = dp[0] == previous_dp;
        previous_dp = dp[0];
        if (ones == 6) begin
          if (bit_value) $fatal(1, "Missing stuffed bit in packet %0d", packet);
          ones = 0;
        end else begin
          ones             = bit_value ? ones + 1 : 0;
          byte_value[bits] = bit_value;
          if (bits == 7) begin
            $write("%02x ", byte_value);
            if (enumerate_device && bytes == 1 && byte_value == 8'ha5) sof_packet = 1;
            bytes = bytes + 1;
            bits  = 0;
          end else begin
            bits = bits + 1;
          end
        end
      end
    end
  end
endmodule

// @formatter: verible
