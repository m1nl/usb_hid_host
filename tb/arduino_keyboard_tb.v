`timescale 1ns/1ps

// Supply descriptor and report bytes at the UKP/HID interface. Execute the
// production microcode to classify the descriptors and select the IN endpoint.
module test;
  parameter KEYBOARD_SUPPORT = 1;
  parameter CLASSIFY = 0, CLASSIFIED = 0, POLL = 0, CONFIGURE_GAMEPAD = 0;
  localparam [10:0] RETURN = 11'h7ff;
  localparam S_OPCODE = 0, S_WAIT = 2, S_TX2 = 10;

  reg clk = 0, reset = 1;
  always #5 clk = ~clk;
  reg ready = 0, strobe = 0, start = 0, save = 0;
  reg [1:0] connected = 0;
  reg [7:0] value = 0;
  reg [2:0] a = 0, b = 0;
  wire [1:0] typ;
  wire full_report;
  wire [7:0] modifiers, k0, k1, k2, k3, k4, k5;

  usb_hid_host #(.KEYBOARD_SUPPORT(KEYBOARD_SUPPORT)) dut (
    .clk(clk), .reset(reset),
    .usb_dp_i(2'b01), .usb_dm_i(2'b00),
    .typ(typ), .full_report(full_report), .key_modifiers(modifiers),
    .key_0(k0), .key_1(k1), .key_2(k2), .key_3(k3), .key_4(k4), .key_5(k5)
  );

  task tick;
    begin @(negedge clk); end
  endtask

  task pause_ukp;
    begin force dut.ukp.state = S_WAIT; end
  endtask

  task enter_ukp(input reg [10:0] address);
    begin
      release dut.ukp.state;
      dut.ukp.pc = address;
      dut.ukp.state = S_OPCODE;
      dut.single_rom.rom.dout = dut.single_rom.rom.mem[address];
    end
  endtask

  task begin_packet;
    begin start = 1; tick; start = 0; ready = 1; end
  endtask

  task byte_in(input reg [7:0] data);
    begin value = data; strobe = 1; tick; strobe = 0; tick; end
  endtask

  task end_packet;
    begin ready = 0; tick; end
  endtask

  task device_descriptor(input reg [15:0] vendor, input reg [15:0] product);
    integer i;
    begin
      begin_packet;
      for (i = 0; i < 16; i = i + 1) begin
        case (i)
          8: byte_in(vendor[7:0]);
          9: byte_in(vendor[15:8]);
          10: byte_in(product[7:0]);
          11: byte_in(product[15:8]);
          default: byte_in(0);
        endcase
      end
      end_packet;
      force dut.save = save;
      force dut.addra = a;
      force dut.addrb = b;
      for (i = 0; i < 4; i = i + 1) begin
        a = i; b = i; save = 1; tick; save = 0; tick;
      end
      release dut.save;
      release dut.addra;
      release dut.addrb;
      if (dut.hid1.vid !== vendor || dut.hid1.pid !== product)
        $fatal(1, "Device descriptor VID/PID capture failed");
    end
  endtask

  task config_descriptor(input reg [71:0] descriptor_tail, input reg [2:0] expected_type);
    integer i;
    begin
      if (dut.hid1.report_mask !== 16'hffff) $fatal(1, "Enumeration mask changed");
      begin_packet;
      byte_in(9); byte_in(2); byte_in(100); byte_in(0); byte_in(3);
      byte_in(1); byte_in(0); byte_in(8'ha0); byte_in(50);
      for (i = 8; i >= 0; i = i - 1) byte_in(descriptor_tail[8*i+:8]);
      end_packet;

      enter_ukp(CLASSIFY);
      while (dut.ukp.pc != CLASSIFIED || dut.ukp.state != S_OPCODE) tick;
      pause_ukp;
      if (dut.typ_next[2:0] !== expected_type)
        $fatal(1, "Expected UKP type %0d, got %0d", expected_type, dut.typ_next[2:0]);
    end
  endtask

  task check_in_token(input reg [15:0] expected_payload);
    reg [31:0] bytes;
    integer count, previous_state;
    begin
      bytes = 0;
      count = 0;
      previous_state = S_OPCODE;
      dut.ukp.wpc[0] = RETURN;
      enter_ukp(POLL);
      while (dut.ukp.pc != RETURN || dut.ukp.state != S_OPCODE) begin
        tick;
        if (dut.ukp.state == S_TX2 && previous_state != S_TX2 &&
            (dut.ukp.insth[3:0] == 6 || dut.ukp.insth[3:0] == 10)) begin
          bytes = (bytes << 8) | {24'b0, dut.ukp.sb};
          count = count + 1;
        end
        previous_state = dut.ukp.state;
      end
      pause_ukp;
      if (count != 4 || bytes !== {16'h8069, expected_payload})
        $fatal(1, "Expected IN token payload %h, got packet %h", expected_payload, bytes);
    end
  endtask

  task key_report(input reg has_id, input reg [7:0] mods, input reg [7:0] first_key);
    reg [47:0] keys;
    integer i;
    begin
      keys = 0;
      begin_packet;
      if (has_id) byte_in(2);
      byte_in(mods); byte_in(0);
      for (i = 0; i < 6; i = i + 1) begin
        keys[8*(5-i)+:8] = first_key == 0 ? 8'b0 : first_key + i;
        byte_in(keys[8*(5-i)+:8]);
      end
      // Short transfers deliver CRC strobes after the report bytes.
      byte_in(8'hac); byte_in(8'hdb);
      end_packet;
      tick;
      if (!full_report || typ !== 2'd1)
        $fatal(1, "Missing keyboard report, type=%0d", typ);
      if ({modifiers, k0, k1, k2, k3, k4, k5} !== (KEYBOARD_SUPPORT ? {mods, keys} : 56'b0))
        $fatal(1, "Keyboard decode failed: modifiers=%h keys=%h%h%h%h%h%h",
               modifiers, k0, k1, k2, k3, k4, k5);
      tick;
    end
  endtask

  // Configuration bytes 9..17, including the first 8 bytes of the CDC IAD
  // or the complete first interface descriptor.
  localparam [71:0] CDC_IAD = 72'h080b00020202000009;
  localparam [71:0] CATERINA = 72'h090400000102020100;
  localparam [71:0] BOOT_KEYBOARD = 72'h090400000103010100;
  localparam [71:0] HID_GAMEPAD = 72'h090400000103000000;
  localparam [71:0] XINPUT_GAMEPAD = 72'h0904000001ff5d0100;

  task gamepad_config(input reg [15:0] vid, input reg [15:0] pid, input reg xinput,
                      input reg [2:0] expected_profile, input reg [15:0] expected_mask);
    begin
      connected = 0; repeat (3) tick;
      device_descriptor(vid, pid);
      config_descriptor(xinput ? XINPUT_GAMEPAD : HID_GAMEPAD, xinput ? 3'd7 : 3'd3);
      dut.ukp.wpc[0] = RETURN;
      enter_ukp(CONFIGURE_GAMEPAD);
      while (dut.ukp.pc != RETURN || dut.ukp.state != S_OPCODE) tick;
      pause_ukp;
      connected = 1; repeat (3) tick;
      if ({dut.hid1.game_profile[0], dut.hid1.report_mask} !== {expected_profile, expected_mask})
        $fatal(1, "Gamepad profile/mask for %h:%h were %d/%h, expected %d/%h",
               vid, pid, dut.hid1.game_profile[0], dut.hid1.report_mask, expected_profile, expected_mask);
    end
  endtask

  integer profile;
  reg [15:0] vendor, product;

  initial begin
    force dut.connerr = 2'b00;
    force dut.port = 1'b0;
    force dut.ukprdy = ready;
    force dut.ukpstb = strobe;
    force dut.ukpstart = start;
    force dut.ukpdat = value;
    force dut.connected = connected;
    force dut.ukp.interval_frame = 1'b0;
    repeat (3) tick;
    reset = 0;
    pause_ukp;

    for (profile = 0; profile < 4; profile = profile + 1) begin
      vendor = profile < 2 ? 16'h2341 : 16'h1b4f;
      product = profile % 2 == 0 ? 16'h8036 : 16'hffff;
      connected = 0; repeat (3) tick;
      device_descriptor(vendor, product);
      config_descriptor(CDC_IAD, 3'd5);
      check_in_token(16'h01ba);  // Address 1, endpoint 4, with CRC5.
      connected = 1; repeat (3) tick;
      if (dut.hid1.report_mask !== 16'h01fe) $fatal(1, "Arduino report mask changed");
      key_report(1, 8'h01, 4);
      key_report(1, 8'h80, 20);
      key_report(1, 0, 0);

      connected = 0; repeat (3) tick;
      config_descriptor(CATERINA, 3'd0);
      config_descriptor(CDC_IAD, 3'd5);
      connected = 1; repeat (3) tick;
      key_report(1, 1, 4);
      key_report(1, 0, 0);
      $display("PASS Arduino profile and Caterina rejection: VID=%h PID=%h KEYBOARD_SUPPORT=%0d",
               vendor, product, KEYBOARD_SUPPORT);
    end

    connected = 0; repeat (3) tick;
    device_descriptor(16'h1234, 16'h5678);
    config_descriptor(CDC_IAD, 3'd0);
    $display("PASS unrelated CDC device rejected");

    for (profile = 0; profile < 2; profile = profile + 1) begin
      connected = 0; repeat (3) tick;
      vendor = profile == 0 ? 16'h1234 : 16'h2341;
      device_descriptor(vendor, 16'h5678);
      config_descriptor(BOOT_KEYBOARD, 3'd1);
      check_in_token(16'h8158);  // Address 1, endpoint 1, with CRC5.
      connected = 1; repeat (3) tick;
      if (dut.hid1.report_mask !== 16'h00ff) $fatal(1, "Boot keyboard report mask changed");
      key_report(0, 2, 4);
      key_report(0, 0, 0);
      $display("PASS ordinary boot keyboard: VID=%h KEYBOARD_SUPPORT=%0d", vendor, KEYBOARD_SUPPORT);
    end

    gamepad_config(16'h2dc8, 16'h9020, 0, 3'd1, 16'h0302);
    gamepad_config(16'h2dc8, 16'h310a, 0, 3'd2, 16'h00ff);
    gamepad_config(16'h0738, 16'h2217, 0, 3'd4, 16'h00ff);
    gamepad_config(16'h0738, 16'h2218, 0, 3'd0, 16'h00ff);
    gamepad_config(16'h2dc8, 16'h9020, 1, 3'd3, 16'h02bd);
    $display("PASS gamepad profile selection and report masks");
    $finish;
  end

  initial begin #100000; $fatal(1, "Test timeout: state=%0d pc=%h", dut.ukp.state, dut.ukp.pc); end
endmodule
