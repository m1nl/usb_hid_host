#!/usr/bin/env python3

# ---------------------------------------------------------------------------
# Copyright 2023 nand2mario
# Copyright 2026 Mateusz Nalewajski
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#
# SPDX-License-Identifier: Apache-2.0
# ---------------------------------------------------------------------------

# This is python implementation of the asukp.pl script.
# It assembles `ukp.s` into hex and raw binary ROM images and writes `ukp.lst`.

import os
import shutil
import sys

branchalign = 8
branchalignlog2 = 3

instructions = {
    "nop": 0,
    "ldi": 0x01,
    "start": 2,
    "out4": 3,
    "hiz": 5,
    "outb": 6,
    "ret": 7,
    "call": 8,
    "bx": 9,
    "outr": 0x0a,
    "dec": 0x0b,
    "save": 0x0c,
    "in": 0x0d,
    "in_status": 0x1d,
    "wait": 0x0e,
    "load": 0x0f,
    "be": 0x09,
    "setconnect": 0x11,
    "bc": 0x19,
    "bnak": 0x29,
    "bstall": 0x39,
    "bnz": 0x49,
    "bz": 0x59,
    "bnf": 0x69,
    "bjmp": 0x79,
    "nextport": 0x10,
    "nextstate": 0x20,
    "ldtype": 0x30,
    "sub": 0x21,
    "settype": 0x31
}

out_registers = {
    "w": 0,
    "token_lo": 1,
    "token_hi": 2,
    "protocol_crc_lo": 3,
    "protocol_crc_hi": 4,
}


def format_instruction(code, operands=None):
    """Format instruction bytes for listing"""
    if code in [12, 15]:  # save, load
        if operands and len(operands) == 2:
            return f"{code:02x} {int(operands[0]):01x} {int(operands[1]):01x}"
        if operands and len(operands) == 1:
            return f"{code:02x} {int(operands[0]):01x}"
        return f"{code:02x} {15:01x} {15:01x}"
    elif code in [1, 0x11, 0x21, 0x31, 3, 6]:  # ldi/out4/outb/ldstate/sub with immediate
        value = int(operands[0], 16) if operands[0].startswith("0x") else int(operands[0])
        return f"{code:02x} {value & 0xFF:02x}"
    elif (code & 0x0f) in [8, 9]:  # jumps
        if((code & 0xf0) == 0xf0):
            return f"{code:02x}"
        else:
            addr = operands[0] if operands else 0
            if (code & 0x0f) in [9]:  # bx
                return f"{code:02x} {addr:02x} ({addr * branchalign:02x})"
            return f"{code:02x} {addr:02x} ({addr * branchalign:02x})"
    return f"{code:02x}"


def main():
    labels = {}
    pc = 0
    source_lines = []  # Store source lines for listing

    # First pass to calculate labels
    with open("ukp.s") as f:
        for line in f:
            source_lines.append(line.rstrip())
            line = line.split(";")[0].strip()
            if not line:
                continue

            if ":" in line:
                label = line.split(":")[0].strip()
                if label in labels:
                    sys.stderr.write(f"{line} already defined\n")
                    sys.exit(1)
                pc = (pc + (branchalign-1)) & ~(branchalign-1)  # Align to 4 or 8-byte boundary
                labels[label] = pc
                print(f"pc={pc:03x}\tlabel={label}")
            else:
                tokens = line.split()
                if not tokens:
                    continue

                opcode = tokens[0]
                if opcode not in instructions:
                    sys.stderr.write(f"syntax error: {line}\n")
                    sys.exit(1)

                print(f"pc={pc:03x}\topcode={opcode}")
                code = instructions[opcode]
                if code in [0xf9]: # bstate
                    pc += len(tokens)
                elif (code & 0xf) in [9]:  # bX
                    pc += 2
                elif code in [12]:  # instructions with operands
                    pc += 3
                elif code in [1, 3, 6, 8, 0x0a, 0x0f, 0x11, 0x21, 0x31]:
                    pc += 2
                else:
                    pc += 1

    # Second pass to generate code and listing
    rom = []
    pc = 0
    listing = []

    with open("ukp.lst", "w") as lst_file:
        lst_file.write("Address  Code    Source\n")
        lst_file.write("-" * 50 + "\n")

        for i, line in enumerate(source_lines):
            orig_line = line
            line = line.split(";")[0].strip()
            comment = orig_line.split(";")[1] if ";" in orig_line else ""

            if ":" in line:
                label = line.split(":")[0].strip()
                # Align PC and add padding
                lst_file.write(f"{pc:04x}    ")
                for i in range(0,((2048-pc) % branchalign)):
                    rom.append(0)
                    lst_file.write("0 ")
                lst_file.write("\n")

                pc = (pc + (branchalign-1)) & ~(branchalign-1)
                line = f"{pc:04x}    {'  ':8}  {orig_line:<30} {comment}".strip()
                lst_file.write(f"{line}\n")
                continue

            tokens = line.split()
            if not tokens:
                line = f"{'  ':8}  {'  ':8}  {orig_line:<30}".strip()
                lst_file.write(f"{line}\n")
                continue

            opcode = tokens[0]
            code = instructions[opcode]
            rom.append(code)

            pc_start = pc

            # Format instruction bytes for listing
            if code in [12]:  # save
                if len(tokens) != 3:
                    sys.stderr.write(f"Malformed instruction: {line}\n")
                    sys.exit(1)
                bytes_str = format_instruction(code, tokens[1:])
                rom.append(int(tokens[1]))
                rom.append(int(tokens[2]))
                pc += 3

            elif code == 0x0a:  # outr
                if len(tokens) != 2 or tokens[1] not in out_registers:
                    sys.exit(f"Invalid OUTR selector: {line}")
                selector = out_registers[tokens[1]]
                bytes_str = f"{code:02x} {selector:02x}"
                rom.append(selector)
                pc += 2

            elif code == 15:  # load
                if len(tokens) != 2:
                    sys.stderr.write(f"Malformed instruction: {line}\n")
                    sys.exit(1)
                bytes_str = format_instruction(code, tokens[1:])
                rom.append(int(tokens[1]))
                pc += 2

            elif code in [1, 3, 6, 0x11, 0x21, 0x31]:  # ldi/out4/outb/outr with immediate
                bytes_str = format_instruction(code, tokens[1:])
                value = int(tokens[1], 16) if tokens[1].startswith("0x") else int(tokens[1])
                rom.append(value & 0xff)
                pc += 2

            elif code in [0xf9]: # bstate
                bytes_str = format_instruction(code)
                for tok in range(1,len(tokens)):
                    label = tokens[tok]                
                    address = labels[label] >> branchalignlog2
                    rom.append(address & 0xff)
                    bytes_str += f" {address:02x}"
                pc += len(tokens)           
            elif (code & 0x0f) in [8, 9]:  # jumps
                label = tokens[1]
                address = labels[label] >> branchalignlog2
                bytes_str = format_instruction(code, [address])
                rom.append(address & 0xff)
                pc += 2

            else:
                bytes_str = format_instruction(code)
                pc += 1

            line = f"{pc_start:04x}    {bytes_str:8}  {orig_line:<30}".strip()
            lst_file.write(f"{line}\n")

    write_mem_file(rom)
    with open("usb_hid_host_rom.bin", "wb") as f:
        f.write(bytes(rom))


def write_mem_file(rom):
    with open("usb_hid_host_rom.mem", "w") as f:
        for value in rom:
            f.write(f"{value:01x}\n")


if __name__ == "__main__":
    main()
