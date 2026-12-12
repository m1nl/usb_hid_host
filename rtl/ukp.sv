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

// Changes by AMR, Nov/Dec 26.
//   Allowed multiple ports to be serviced by one instance
//   Increased opcode width to 8 bits
//   Duplicated W register, one per port
//   Added NEXTPORT instructions
//   Added SUB instruction used for comparing VID / PID
//   Added SETTYPE instruction to set keyboard/mouse/gamepad/x_input/arduino flags.

// UKP command sequencer supports the folowing opcodes:
//
// xx00 0000 - NOP
//
// xx00 0001 - LDI      - load the next byte into the W register
// xxxx 0010 - START    - begin a read transaction
// xxxx 0011 - OUT4     - write 2 pairs of 4 bits to the p & m lines (allows writing single-ended values)
// xxxx 0100 - unused
// xxxx 0101 - HIZ      - disable drivers
// xxxx 0110 - OUTB     - write 8 bits of differential data
// xxxx 0111 - RET      - jump to contents of the top link register, pulling contents of 2nd link register
// xxxx 1000 - CALL     - push next PC to top link register, pushing existing contents to 2nd link register
// 0ccc 1001 - Bx       - conditional branch:
//    Condition codes:
//    0 : BE     -  error (eop, connected && !di, !FULL_SPEED && |dpi
//    1 : BC     -  connected
//    2 : NAK    -  nak received
//    3 : STALL  -  stall received
//    4 : NZ     -  W register is non-zero
//    5 : Z      -  W regsiter is zero
//    6 : Full speed
//    7 : JMP    -  always branch
// xxxx 1010 - OUTR     - send a byte selected by the next instruction byte
// xxxx 1011 - DEC      - reduce W register by 1
// xxxx 1100 - SAVE     - Save an incoming data word to register n
// 0001 1101 - IN_STATUS - receive an empty DATA packet for control status
// xxxx 1110 - WAIT     - Wait for the next frame interval
// xxxx 1111 - LOAD     - Load the contents of register n

// xx01 0000 - NEXTPORT
// xx01 0001 - SETCONNECT - low bit to port's "connected" flag.
// xx10 0001 - SUB      - subtract literal value from W
// xx11 0001 - SETTYPE  - store literal value to the port's type register


`default_nettype none
`timescale 1ns / 1ps

module ukp #(
  parameter PORTS = 2,
  parameter FULL_SPEED = 1
) (
  input wire clk,
  input wire reset,

  input  wire [PORTS-1:0] usb_dm_i, usb_dp_i, // USB D- and D+
  output wire [PORTS-1:0] usb_dm_o, usb_dp_o, // USB D- and D+
  output wire [PORTS-1:0] usb_oe,             // USB OE

  output reg  ukprdy,   // data frame is outputing
  output reg  ukpstb,   // strobe for a byte within the frame
  output reg  ukpstart, // marks start of read transaction
  output reg  [7:0] ukpdat,   // output data when ukpstb = 1

  output reg  [2:0] addra,
  output reg  [2:0] addrb,
  output reg  save,
  output wire [7:0] save_w,
  output reg  load,
  input  wire [7:0] load_data,

  output wire [10:0] rom_addr,
  input  wire [7:0] rom_dout,
  output wire       rom_en,

  output reg  [PORTS-1:0] connected,
  output reg [PORTS*3-1:0] typ,
  output reg  [PORTS-1:0] full_speed,
  output wire [PORTS-1:0] connerr,
  output wire busy,
  output reg [$clog2(PORTS-1):0] port
);

// input filter parameters
localparam RX_FILTER  = 3;  // last 3 samples
localparam EOP_FILTER = 3;
localparam SUM_WIDTH  = $clog2(RX_FILTER + 1) + 1;  // +/- 3 range

wire [3:0] inst;
wire [3:0] inst_high;
wire       polarity;
wire       sample;
wire       transmission;
wire       data01;
wire       payload;
wire       di;
wire       dbit;
wire       timing_0, timing_1, timing_rx;

reg  [7:0] insth;  // current instruction
reg  [7:0] wk [PORTS-1:0];  // W register
// Microcode loads W before the packet and leaves it stable through transmission.
wire [7:0] tx_value = wk[port];
assign save_w = tx_value;
wire [10:0] poll_token = {tx_value[3:0], 7'd1};

// SET_PROTOCOL(boot) has only one variable byte, wIndex[7:0].
// The CRC16 for interface 0 is e0c6. Each mask is the CRC change
// caused by flipping one bit of the interface number.
wire [15:0] protocol_crc =
    16'he0c6 ^ ({16{tx_value[0]}} & 16'hfc01)
             ^ ({16{tx_value[1]}} & 16'hb801)
             ^ ({16{tx_value[2]}} & 16'h3001)
             ^ ({16{tx_value[3]}} & 16'h6002)
             ^ ({16{tx_value[4]}} & 16'hc004)
             ^ ({16{tx_value[5]}} & 16'hc00b)
             ^ ({16{tx_value[6]}} & 16'hc015)
             ^ ({16{tx_value[7]}} & 16'hc029);

// Interrupt polls always use USB address 1.
function automatic [4:0] token_crc5(input [3:0] endpoint);
  case (endpoint)
    4'h0: token_crc5 = 5'h1d;
    4'h1: token_crc5 = 5'h0b;
    4'h2: token_crc5 = 5'h18;
    4'h3: token_crc5 = 5'h0e;
    4'h4: token_crc5 = 5'h17;
    4'h5: token_crc5 = 5'h01;
    4'h6: token_crc5 = 5'h12;
    4'h7: token_crc5 = 5'h04;
    4'h8: token_crc5 = 5'h09;
    4'h9: token_crc5 = 5'h1f;
    4'ha: token_crc5 = 5'h0c;
    4'hb: token_crc5 = 5'h1a;
    4'hc: token_crc5 = 5'h03;
    4'hd: token_crc5 = 5'h15;
    4'he: token_crc5 = 5'h06;
    4'hf: token_crc5 = 5'h10;
    default: token_crc5 = 0;
  endcase
endfunction

reg  [7:0] sb;  // out value
reg  [2:0] sadr;  // out4 / outb write ptr
reg  [7:0] data;  // received data
reg  [2:0] nrztxct, nrzrxct;  // NRZI trans/recv count for bit stuffing
reg  [8:0] bitaddr;  // 0~512
reg  [2:0] timing;  // T register (0~7)
reg  [2:0] prescaler;  // clock prescaler for low-speed
reg [15:0] interval = 1;  // frame interval counter
reg  [7:0] delay    = 1;  // inter-packet delay counter
reg  [9:0] conct [PORTS-1:0];  // watchdog counter

reg [1:0] ug, up, um;
reg eop, did, dis, cond, eot, nak, stall;

reg [RX_FILTER-1:0] dpi, dmi;

reg signed [SUM_WIDTH-1:0] dsum, sum;

reg [4:0] state, state_next;
reg [10:0] pc, pc_next;
reg [3:0] pc_step;
reg pc_override;
reg [10:0] wpc [0:1];

`ifdef VERILATOR
wire interval_frame = interval == 30;
`else
wire interval_frame = interval == (FULL_SPEED ? 60000 : 12000) / PORTS;
`endif

`ifdef VERILATOR
wire timeout = 0;
`else
wire timeout = delay >= (FULL_SPEED && full_speed[port] ? 90 : 144);  // 18 x bit time
`endif

assign polarity = full_speed[port];

//input mux
wire usb_dm_in = usb_dm_i[port];
wire usb_dp_in = usb_dp_i[port];

// Output mux
genvar p;
for (p=0;p<PORTS;++p) begin : phyloop
  assign usb_dp_o[p] = up[p];
  assign usb_dm_o[p] = um[p];
  assign usb_oe[p]   = ug[p];
  assign connerr[p] = (&conct[p]) && (di || connected[p]);
end

integer i;

always @(*) begin
  sum = 0;

  for (i = 0; i < RX_FILTER; i = i + 1)
    sum = sum
      + {{(SUM_WIDTH-1){1'b0}}, dpi[i]}
      - {{(SUM_WIDTH-1){1'b0}}, dmi[i]};
end

always @(posedge clk) begin
  dpi <= {dpi[RX_FILTER-2:0], usb_dp_in};
  dmi <= {dmi[RX_FILTER-2:0], usb_dm_in};

  dsum <= sum;
  eop  <= dpi[EOP_FILTER-1:0] == dmi[EOP_FILTER-1:0];
end

assign di   = (dsum < 0) ^ polarity;
assign dbit = sb[7 - sadr[2:0]];
wire tx_stuff = ug[port] && nrztxct == 6;
wire status_rx = insth == 8'h1d;

// state machine
localparam S_OPCODE = 0;
localparam S_SYNC   = 1;
localparam S_WAIT   = 2;
localparam S_LDI0   = 3;
localparam S_BX     = 4;
localparam S_B0     = 5;
localparam S_HIZ    = 6;
localparam S_RX0    = 7;
localparam S_RX1    = 8;
localparam S_TX0    = 9;
localparam S_TX2    = 10;
localparam S_SAVE0  = 11;
localparam S_SAVE1  = 12;
localparam S_LOAD0  = 13;
localparam S_LOAD1  = 14;
localparam S_LOAD2  = 15;

assign inst     = rom_dout[3:0];
assign inst_high= rom_dout[7:4];
assign rom_addr = pc_next;
assign rom_en   = state_next != S_SYNC &&
                  state_next != S_WAIT &&
                  state_next != S_HIZ &&
                  state_next != S_RX0 &&
                  state_next != S_RX1 &&
                  state_next != S_TX2 &&
                  state_next != S_LOAD1 &&
                  state_next != S_LOAD2;

assign timing_0  = timing == 0 && prescaler == 0;
assign timing_1  = timing == 1 && prescaler == 0;
assign timing_rx = timing == 2 && prescaler == 0;

assign sample       = state == S_RX1 && timing_rx;
assign transmission = state == S_TX2 && timing_0;

// following flags have to be combined with sample
assign data01  = bitaddr == 16 && (data[3:0] == 4'b0011 || data[3:0] == 4'b1011);
assign payload = nrzrxct != 6 && bitaddr > 15 && !eop;

assign busy = insth[3:0] != 14;  // op!=WAIT

wire cond_op_be = eop || (connected[port] && !di) || (!FULL_SPEED && (|dpi));

// branch condition
always @(posedge clk) begin
  case (inst_high[2:0])
    0: cond = cond_op_be; // eop || (connected && !di) || (!FULL_SPEED && (|dpi));  // op=BE
    1: cond = connected[port];  // op=BC
    2: cond = nak;  // op=BNAK
    3: cond = stall;  // op=BSTALL
    4: cond = wk[port] > 0;  // op=BNZ
    5: cond = wk[port] == 0;  // op=BZ
    6: cond = !FULL_SPEED || !full_speed[port];  // op=BNF
    7: cond = 1;  // op=BJMP
    default: cond = 0;
  endcase
  if(inst != 9)
    cond = 1;
end

// state machine sequential
always @(posedge clk) begin
  state <= state_next;
  pc    <= pc_next;
end

// state machine combinational
always @(*) begin
  pc_step = 4'd1;
  pc_override = 0;
  pc_next = 0;
  if (reset || (&conct[port])) begin
    state_next = S_OPCODE;
    pc_override = 1;
    pc_next    = 0;

  end else begin
    state_next = state;


    case (state)
      S_OPCODE: begin
        case (inst)
          0: ;  // op=NOP
          1: state_next = S_LDI0;  // op=LDI, SETSTATE, SETCONNECT
          2: ;  // op=START
          3: state_next = S_TX0;  // op=OUT4
          4: ;
          5: begin
            state_next = S_HIZ;
            pc_step = 4'd0;
          end  // op=HIZ
          6: state_next = S_TX0;  // op=OUTB
          7: begin pc_override = 1; pc_next = wpc[0]; end  // op=RET
          8: state_next = S_B0;  // op=CALL
          9: state_next = S_BX;  // op=BX
          10: state_next = S_TX0;  // op=OUTR
          11: ;  // op=DEC
          12: state_next = S_SAVE0;  // op=SAVE
          13: begin
            state_next = S_RX0;
            pc_step = 4'd0;
          end  // op=IN
          14: begin
            state_next = S_WAIT;
            pc_step = 4'd0;
          end  // op=WAIT
          15: state_next = S_LOAD0;  // op=LOAD
          default: ;
        endcase
      end
      S_SYNC: begin
        if (timing_1)
          state_next = S_OPCODE;
        else
          pc_step = 4'd0;
      end
      S_WAIT: begin
        if (interval_frame)
          state_next = S_OPCODE;
        else
          pc_step = 4'd0;
      end
      S_LDI0: state_next = S_OPCODE;
      S_BX: begin
        if (cond) begin
          state_next = S_OPCODE;
          pc_override = 1;
          pc_next    = {inst_high, inst, 3'b0};
        end else begin
          state_next = S_OPCODE;
          pc_step = 4'd1;
        end
      end
      S_B0: begin
        state_next = S_OPCODE;
        pc_override = 1;
        pc_next    = {inst_high, inst, 3'b0};
      end
      S_RX0: begin
        // dsum == 0 is undefined
        if (!di && dsum != 0)
          state_next = S_RX1;
        else if (timeout)  // timeout
          state_next = S_SYNC;
        else
          pc_step = 4'd0;
      end
      S_HIZ: begin
        pc_step = 4'd0;
        if (timing_0)
          state_next = S_SYNC;
      end
      S_RX1: begin
        if (timing_rx && eop)
          state_next = S_SYNC;
        else
          pc_step = 4'd0;
      end
      S_TX0: begin
        state_next = S_TX2;
        pc_step = 4'd0;
      end
      S_TX2: begin
        if (sadr == 0 && timing_0 && !tx_stuff)
          state_next = S_OPCODE;
        else
          pc_step = 4'd0;
      end
      S_SAVE0: state_next = S_SAVE1;
      S_SAVE1: state_next = S_OPCODE;
      S_LOAD0: begin
        state_next = S_LOAD1;
        pc_step = 4'd0;
      end
      S_LOAD1: begin
        state_next = S_LOAD2;
        pc_step = 4'd0;
      end
      S_LOAD2: state_next = S_OPCODE;
      default: state_next = S_OPCODE;
    endcase
  end
  if (!pc_override)
    pc_next = pc + {7'b0, pc_step};
end

integer tp; // Timeout port

always @(posedge clk) begin
  if (reset) begin
    timing <= 0;
    prescaler <= 0;
    bitaddr <= 0;
    nak <= 0;
    stall <= 1;
    eot <= 0;
    interval <= 1;
    delay <= 1;
    ukpstb <= 1'b0;
    ukprdy <= 1'b0;
    ukpstart <= 1'b0;
    port <= 0;
  end else begin
    // ensure strobe
    save <= 1'b0;
    load <= 1'b0;
    ukpstb <= 0;
    ukpstart <= 0;

    // div-5 prescaler for low-speed (60MHz -> 12MHz)
    if (FULL_SPEED && !full_speed[port])
      prescaler <= (prescaler == 4) ? 0 : prescaler + 1;
    else
      prescaler <= 0;

    // oversampling - 8 for low-speed, 5 for high-speed
    // dsum == 0 is undefined
    did <= di;
    if (!ug[port] && did != di && dsum != 0)
      timing <= 1;
    else if (prescaler == 0) begin
      timing <= timing + 1;

      if (FULL_SPEED && full_speed[port] && timing == 4)
        timing <= 0;
    end

    // framing
    if (interval_frame)
      interval <= 1;
    else
      interval <= interval + 1;

    // inter-packet delay
    if (!timeout && prescaler == 0)
      delay <= delay + 1;

    // The branch flag nak persists across NEXTPORT. Only the PID sample
    // belongs to the port that received the handshake.
    if (ukpstb || (connected[port] && sample && bitaddr == 16 && data[3:0] == 4'ha))
      conct[port] <= 0;
    else if (interval_frame)
      conct[port] <= conct[port] + 1;

    // state machine register outputs
    case (state)
      S_OPCODE: begin
        insth <= {inst_high,inst};
        case (inst)
          0: begin  // op=NOP, NEXTPORT
            case (inst_high[1:0])
              2'b00: ;      // NOP
              2'b01: begin  // NEXTPORT
                if (port == $bits(port)'(PORTS-1))
                  port <= 0;
                else
                  port <= port + 1;
              end
              default: ;
            endcase
          end
          1: ;  // op=LDI
          2: begin
            ukpstart <= 1;
          end  // op=START
          3: begin
            sadr <= 3;
          end  // op=OUT4
          4: ;
          5: ;  // op=HIZ
          6: begin
            sadr <= 7;
          end  // op=OUTB
          7: begin
            wpc[0] <= wpc[1];
          end  // op=RET
          8: begin
            wpc[0] <= pc + 2;
            wpc[1] <= wpc[0];
          end  // op=CALL
          9: begin  // op=BX
            case (inst_high)
              0: begin
                if (!cond_op_be && !connected[port] && FULL_SPEED)
                  full_speed[port] <= dpi[0];
              end  // op=BE
              default: ;
            endcase
          end
          10: sadr <= 7;  // op=OUTR
          11: begin
            if (wk[port] > 0)
              wk[port] <= wk[port] - 1;
          end  // op=DEC
          12: ;  // op=SAVE
          13: ;  // op=IN
          14: ;  // op=WAIT
          15: ;  // op=LOAD
          default: ;
        endcase
      end
      S_SYNC: begin
        if (timing_0)
          ukprdy <= 1'b0;
      end
      S_WAIT: begin
        // Start each port slot at a fixed bit phase, even after a speed change.
        timing <= 0;
        prescaler <= 0;
      end
      S_LDI0: begin
        case(insth[5:4])
          2'b00 : wk[port] <= {inst_high,inst};            // LDI
          2'b01 : begin                                    // LDSTATE
            connected[port] <= inst[0];
            conct[port]     <= 0;
          end
          2'b10 : wk[port] <= wk[port] - {inst_high,inst}; // SUB
          2'b11 : begin
`ifdef YOSYS
            typ[port*3+2:port*3] <= inst[2:0]; // SETTYPE
`else // For diamond compatibility - will need adjusting for more than 2 ports.
            if(port[0])
              typ[5:3] <= inst[2:0];
            else
              typ[2:0] <= inst[2:0];
`endif
          end
          default : ;
        endcase
      end
      S_HIZ: begin
        if (timing_0) begin
          ug[port] <= 0;
        end
      end
      S_RX0: begin
        bitaddr <= 0;
        nak     <= 0;
        stall   <= 1;
        eot     <= 0;
        nrzrxct <= 0;
        timing  <= 0;
        ukprdy  <= 1'b0;
        dis     <= 1;
      end
      S_RX1: begin
        if (timing_rx) begin
          if (data01) begin
            wk[port]     <= wk[port] - 1 + 16;  // increase by size of CRC16
            ukprdy <= 1'b1;            // mark valid packet bytes
          end else if (payload && wk[port] > 0)
            wk[port] <= wk[port] - 1;
          else if (eot) begin
            ukprdy <= 1'b0;
            delay  <= 1;
          end
        end
      end
      S_TX0: begin
        if (insth[3:0] == 10) begin
          case (inst[2:0])
            0: sb <= tx_value;
            1: sb <= poll_token[7:0];
            2: sb <= {token_crc5(tx_value[3:0]), poll_token[10:8]};
            3: sb <= protocol_crc[7:0];
            4: sb <= protocol_crc[15:8];
            default: sb <= 8'b0;
          endcase
        end else begin
          sb <= {inst_high, inst};
        end
      end
      S_TX2: begin
        delay <= 1;
      end
      S_SAVE0: begin
        addra <= inst[2:0];
      end
      S_SAVE1: begin
        addrb <= inst[2:0];
        save <= 1'b1;
      end
      S_LOAD0: begin
        addra <= inst[2:0];
        load <= 1'b1;
      end
      S_LOAD1: ;
      S_LOAD2: begin
        wk[port] <= load_data;
        sb <= load_data;
      end
      default: ;
    endcase

    // Sampling
    if (sample) begin
      ug[port] <= 0;
      dis <= di;
      eot <= (eop || wk[port] == 0);  // eop or packet length
      if (bitaddr == 16) begin
        nak   <= data[3:0] == 4'b1010;
        stall <= data[3:0] == 4'b1110;
      end
      // An empty DATA packet contains SYNC, PID and the two CRC bytes.
      if (status_rx && eop && (!ukprdy || bitaddr != 32))
        stall <= 1'b1;
      if (nrzrxct != 6 && !(&bitaddr)) begin  // ensure bitaddr won't overflow
        data[6:0] <= data[7:1];
        data[7]   <= dis == di;  // testing bit equality
        bitaddr   <= bitaddr + 1;
      end
      if (dis == di)
        nrzrxct <= nrzrxct + 1;
      else
        nrzrxct <= 0;
      // A stuffed bit holds bitaddr; defer the byte strobe to the next data bit.
      if (ukprdy && nrzrxct != 6 && bitaddr[2:0] == 3'b000) begin
        ukpdat <= data;
        if (wk[port] >= 15)  // ignore last two bytes (CRC of last part-packet)
          ukpstb <= 1'b1;
      end
    end

    // Transmission
    if (transmission) begin
      ug[port] <= 1;
      // A stuffed bit is sent before the pending bit or the EOP.
      if (tx_stuff) begin
        up[port] <= ~up[port];
        um[port] <= up[port];
        nrztxct <= 0;
      end else if (insth[3:0] == 6 || insth[3:0] == 10) begin
        up[port] <= dbit ? up[port] : ~up[port];
        um[port] <= dbit ? ~up[port] : up[port];
        if (!ug[port] || !dbit)
          nrztxct <= 0;
        else
          nrztxct <= nrztxct + 1;
      end else begin  // op=OUT4
        up[port] <= sb[{sadr[2] | ~polarity, sadr[1:0]}];
        um[port] <= sb[{sadr[2] |  polarity, sadr[1:0]}];
        nrztxct <= 0;
      end
      if (!tx_stuff && sadr > 0)
        sadr <= sadr - 1;
    end
  end

  for(tp=0;tp<PORTS;++tp) begin : timeoutloop
    if (reset | (&conct[tp])) begin
      conct[tp] <= 0;
      connected[tp] <= 0;
      full_speed[tp] <= FULL_SPEED;
      // Release the lane on host reset or watchdog expiry. Firmware
      // asserts a USB bus reset explicitly with OUT4.
      ug[tp] <= 1'b0;
      up[tp] <= FULL_SPEED;
      um[tp] <= !FULL_SPEED;
    end
  end
end

endmodule
`default_nettype wire
// vim:ts=2 sw=2 tw=120 et
