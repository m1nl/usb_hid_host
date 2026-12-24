"""Check transmitted USB packets and reset timing with Icarus Verilog."""

from pathlib import Path
import re
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
OUT4 = 3
HIZ = 5
OUTB = 6
RET = 7
CALL = 8
OUTR = 10
WAIT = 14
EOP = [OUT4, 3, HIZ]
ROM_SIZE = 2048


def run(args, cwd=None):
    result = subprocess.run(args, cwd=cwd, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True)
    if result.returncode:
        raise RuntimeError(f"{args[0]} failed:\n{result.stdout}")
    return result.stdout


def crc(length, polynomial, value, bit_count):
    remainder = (1 << length) - 1
    for bit in range(bit_count):
        feedback = (remainder ^ (value >> bit)) & 1
        remainder = (remainder >> 1) ^ (polynomial if feedback else 0)
    return remainder ^ ((1 << length) - 1)


def token(endpoint, pid=0x69):
    field = 1 | (endpoint << 7)
    return [0x80, pid, field & 255, (field >> 8) | (crc(5, 0x14, field, 11) << 3)]


def set_protocol(interface):
    payload = bytes([0x21, 0x0b, 0, 0, interface, 0, 0, 0])
    checksum = crc(16, 0xa001, int.from_bytes(payload, "little"), 64)
    return [0x80, 0xc3, *payload, checksum & 255, checksum >> 8]


def write_image(work, image):
    assert len(image) <= ROM_SIZE
    padded = image + [0] * (ROM_SIZE - len(image))
    (work / "usb_hid_host_rom.mem").write_text("".join(f"{byte:02x}\n" for byte in padded))


def verify(work, image, packets, description, *arguments):
    write_image(work, image)
    log = run(["vvp", "./tx.vvp", f"+packets={len(packets)}", *arguments], cwd=work)
    got = [[int(byte, 16) for byte in line.split()] for line in log.splitlines()
           if re.fullmatch(r"(?:[0-9a-f]{2} )+", line)]
    assert got == packets, (description, got, packets)
    return log


def device_regs(vid, pid, typ):
    values = [vid & 255, vid >> 8, pid & 255, pid >> 8, 0, typ]
    return [f"+reg{i}={value:x}" for i, value in enumerate(values)]


def check_transmission(work, image, labels):
    program = EOP.copy()
    for endpoint in range(16):
        program += [1, endpoint, OUTB, 0x80, OUTB, 0x69, OUTR, 1, OUTR, 2] + EOP
    verify(work, program, list(map(token, range(16))), "all CRC5s")

    program = image.copy()
    program[:8] = EOP + [0x0f, 4, CALL, labels["in1x_selected"] >> 3, WAIT]
    verify(work, program, [token(13)], "endpoint loaded into W", "+reg4=d")

    program = image.copy()
    program[:6] = EOP + [CALL, labels["in1x"] >> 3, WAIT]
    profiles = [
        (0, 0, 1, 1), (0x2341, 0, 5, 4), (0x2dc8, 0x301c, 7, 4),
        (0x2dc8, 0x310a, 7, 4), (0xfeed, 0x0adb, 1, 2),
        (0xfeed, 0x0adb, 6, 1), (0x1c40, 0x04d4, 1, 3),
        (0x1c40, 0x04d4, 0, 2), (0x1c40, 0x04d4, 2, 1),
    ]
    for vid, pid, typ, endpoint in profiles:
        verify(work, program, [token(endpoint)], f"{vid:04x}:{pid:04x}, type {typ}",
               *device_regs(vid, pid, typ))

    # Use the ROM's SET_PROTOCOL serializer with every possible interface byte.
    # Return after transmission so this sweep can reuse the same ROM routine.
    entry = labels["set_protocol"]
    end = next(addr for addr in range(entry, entry + 30, 2) if image[addr] == OUT4)
    for first in range(0, 256, 32):
        program = image.copy()
        program[end + 3] = RET
        sequence = EOP.copy()
        interfaces = range(first, first + 32)
        for interface in interfaces:
            sequence += [1, interface, CALL, entry >> 3]
        program[:len(sequence)] = sequence
        verify(work, program, list(map(set_protocol, interfaces)), f"SET_PROTOCOL {first}..{first+31}")

def data_packet(pid, payload):
    bits = int.from_bytes(bytes(payload), "little")
    checksum = crc(16, 0xa001, bits, 8 * len(payload))
    return [pid, *payload, checksum & 255, checksum >> 8]


def interface(number, protocol, ep, alternate=0, subclass=1):
    return [9, 4, number, alternate, 1, 3, subclass, protocol, 0,
            9, 0x21, 0x11, 0x01, 0, 1, 0x22, 90, 0,
            7, 5, 0x80 | ep, 3, 8, 0, 4]


def write_responses(work, responses):
    response_image = [byte for reply in responses for byte in (len(reply), *reply)]
    response_image += [255] * (4096 - len(response_image))
    (work / "usb_responses.mem").write_text("".join(f"{byte:02x}\n" for byte in response_image))


def check_xinput_init(work, image, labels):
    # Start just after SET_CONFIGURATION with the X-Input type selected.
    entry = 0x7f0
    program = image + [0] * (entry - len(image)) + EOP + [
        0x31, 7, CALL, labels["configure_gamepad"] >> 3, 0x79, labels["xinput_init"] >> 3]
    ack, nak, stall = [0xd2], [0x5a], [0x1e]
    led = [token(2, 0xe1), [0x80, *data_packet(0xc3, [1, 3, 2])]]
    setup = [token(0, 0x2d), [0x80, *data_packet(0xc3, [0xc1, 1, 0, 1, 0, 0, 20, 0])]]
    # Neutral 20-byte interrupt report from the 8BitDo M30 receiver (045e:028e).
    report = bytes.fromhex("00 14 00 00 00 00 80 00 7f 00 80 00 7f 00 00 00 00 00 00 00")

    def check(name, led_replies, setup_reply, data_replies, status_replies):
        expected = led * len(led_replies) + setup
        for reply in data_replies:
            expected.append(token(0))
            if reply and reply != stall:
                expected.append([0x80, *ack])
        for _ in status_replies:
            expected.extend([token(0, 0xe1), [0x80, *data_packet(0x4b, [])]])
        expected.extend([token(1), [0x80, *ack]])
        responses = [*led_replies, setup_reply, *data_replies, *status_replies, data_packet(0xc3, report)]
        write_responses(work, responses)
        log = verify(work, program, expected, f"X-Input {name}", "+enumerate_device", f"+entry={entry:x}")
        assert log.count("REPORT 3 ") == 1, (name, log)

    check("SETUP STALL", [ack], stall, [], [])
    check("SETUP NAK", [ack], nak, [], [])
    check("SETUP timeout", [ack], [], [], [])
    check("IN STALL", [ack], ack, [stall], [])
    check("IN timeout", [ack], ack, [[]], [])
    check("split IN", [ack], ack, [data_packet(0x4b, range(8)), data_packet(0xc3, range(8, 16)),
                                   data_packet(0x4b, range(16, 20))], [nak, ack])

    data = [data_packet(0x4b, range(20))]
    check("IN success", [ack], ack, data, [ack])
    for name, replies in [
        ("STALL", [stall]), ("timeout", [[]]), ("NAK then ACK", [nak, ack]),
        ("repeated NAK then STALL", [nak, nak, stall]), ("repeated NAK then timeout", [nak, nak, []]),
    ]:
        check(f"LED {name}", replies, ack, data, [ack])
        check(f"OUT status {name}", [ack], ack, data, replies)
    check("both busy then ACK", [nak] * 10 + [ack], ack, data, [nak] * 10 + [ack])


def check_set_address(work, image, labels):
    entry = 0x7f0
    program = image + [0] * (entry - len(image)) + EOP + [0x79, labels["initialise"] >> 3]
    ack, nak, stall = [0xd2], [0x5a], [0x1e]
    zlp = data_packet(0x4b, [])
    setup = [[0x80, 0x2d, 0, 0x10], [0x80, *data_packet(0xc3, [0, 5, 1, 0, 0, 0, 0, 0])]]
    for name, replies, success in [
        ("ok", [ack, zlp], True),
        ("empty DATA0", [ack, data_packet(0xc3, [])], True),
        ("busy", [ack, nak, nak, zlp], True),
        ("setup NAK", [nak], False),
        ("setup STALL", [stall], False),
        ("setup timeout", [[]], False),
        ("status STALL", [ack, stall], False),
        ("status timeout", [ack, []], False),
        ("status ACK only", [ack, ack], False),
        ("status payload", [ack, data_packet(0x4b, [1])], False),
        ("long status payload", [ack, data_packet(0x4b, [1] * 16)], False),
        ("busy then STALL", [ack, nak, stall], False),
    ]:
        write_responses(work, replies)
        expected = setup + [[0x80, 0x69, 0, 0x10]] * (len(replies) - 1)
        if success:
            expected.append([0x80, *ack])
        stop = labels["address_recovery" if success else "connerr"]
        log = verify(work, program, expected, f"SET_ADDRESS {name}", "+enumerate_device",
                     f"+entry={entry:x}", f"+stop_pc={stop:x}")
        assert f"STOP {stop:03x}" in log, (name, log)


def switch_reports():
    # Each tuple gives the wire payload and the expected L R U D, A B X Y,
    # Select Start, and Z L C R bits. Only the first nine bytes are decoded.
    neutral = "0000 0000 00 0000"
    yield bytes.fromhex("81 02").ljust(64, b"\0"), neutral
    for fields, expected in [
        ("08 00 00 00 08 7f", "0000 1000 00 0000"),  # A
        ("04 00 00 00 08 7f", "0000 0100 00 0000"),  # B
        ("40 00 00 00 08 7f", "0000 0000 00 0010"),  # C
        ("02 00 00 00 08 7f", "0000 0010 00 0000"),  # X
        ("01 00 00 00 08 7f", "0000 0001 00 0000"),  # Y
        ("00 00 40 00 08 7f", "0000 0000 00 1000"),  # Z
        ("00 00 80 00 08 7f", "0000 0000 00 0100"),  # L
        ("80 00 00 00 08 7f", "0000 0000 00 0001"),  # R
        ("00 01 00 00 08 7f", "0000 0000 10 0000"),  # Select
        ("00 02 00 00 08 7f", "0000 0000 01 0000"),  # Start
        ("00 00 00 00 08 ff", "0010 0000 00 0000"),  # Up
        ("00 00 00 00 08 00", "0001 0000 00 0000"),  # Down
        ("00 00 00 00 00 7f", "1000 0000 00 0000"),  # Left
        ("00 00 00 f0 0f 7f", "0100 0000 00 0000"),  # Right
        ("00 00 0a 00 08 7f", "1010 0000 00 0000"),  # Digital up-left
        ("00 00 05 00 08 7f", "0101 0000 00 0000"),  # Digital down-right
        ("00 00 00 00 08 7f", neutral),
    ]:
        yield bytes.fromhex("30 da 71 " + fields).ljust(64, b"\0"), expected
    yield bytes.fromhex("30 da 71 ff ff ff 00 08"), neutral  # Missing Y


def check_enumeration(work, image, labels, speed):
    scenarios = [
        ("combo with no matching VID/PID", interface(0, 1, 1) + interface(1, 2, 2),
         [(0, "ok"), (1, "ok")], [1, 2, 1, 2, 1, 2, 1]),
        ("empty DATA0 status", interface(0, 1, 1) + interface(1, 2, 2),
         [(0, "ok"), (1, "empty_data0")], [1, 2]),
        ("unexpected status ACK fallback", interface(0, 1, 1) + interface(1, 2, 2),
         [(0, "ok"), (1, "status_ack")], [1, 1]),
        ("nonempty DATA status fallback", interface(0, 1, 1) + interface(1, 2, 2),
         [(0, "ok"), (1, "status_payload")], [1, 1]),
        ("mouse STALL fallback", interface(0, 1, 1) + interface(1, 2, 2),
         [(0, "ok"), (1, "stall")], [1, 1]),
        ("mouse NAK fallback", interface(0, 1, 1) + interface(1, 2, 2),
         [(0, "ok"), (1, "nak")], [1, 1]),
        ("mouse timeout fallback", interface(0, 1, 1) + interface(1, 2, 2),
         [(0, "ok"), (1, "timeout")], [1, 1]),
        ("keyboard-only", interface(0, 1, 1), [(0, "ok"), (1, "setup_stall")], [1, 1]),
        ("mouse-only", interface(0, 2, 1), [(0, "ok")], [1, 1]),
        ("non-boot gamepad", interface(0, 0, 1, subclass=0), [], [1, 1]),
        ("report setup STALL", interface(0, 0, 1, subclass=0), [], [1]),
        ("report IN STALL", interface(0, 0, 1, subclass=0), [], [1]),
        ("report status STALL", interface(0, 0, 1, subclass=0), [], [1]),
        ("TMK legacy", interface(0, 1, 1) + interface(1, 2, 2) + interface(2, 0, 3),
         [(0, "ok")], [2, 1]),
    ]
    if speed:
        switch = list(bytes.fromhex(
            "09 04 00 00 02 03 00 00 00 09 21 11 01 00 01 22 cb 00 "
            "07 05 81 03 40 00 04 07 05 02 03 40 00 08"))
        scenarios.append(("Switch Pro", switch, [], []))
        # A partial ID match must keep the nine-byte probe and skip 80 04.
        scenarios.append(("Switch VID only", switch, [], [1]))
        scenarios.append(("Switch PID only", switch, [], [1]))
        # The paired 8BitDo receiver presents X-Input before its boot keyboard.
        receiver = list(bytes.fromhex(
            "09 04 00 00 02 ff 5d 01 00 "
            "11 21 00 01 01 25 81 14 00 00 00 00 13 02 08 00 00 "
            "07 05 81 03 20 00 01 07 05 02 03 20 00 01"))
        scenarios.append(("8BitDo 3106", receiver + interface(1, 1, 3), [], []))
    entry = 0x7f0
    program = image + [0] * (entry - len(image)) + EOP + [0x79, labels["initialise"] >> 3]

    for name, descriptors, protocols, endpoints in scenarios:
        max_packet = 64 if speed and name not in ("mouse-only", "TMK legacy") else 8
        vid_pid = [0xed, 0xfe, 0xdb, 0x0a] if name == "TMK legacy" else [0x34, 0x12, 0xcd, 0xab]
        is_switch = name == "Switch Pro"
        if is_switch:
            vid_pid = [0x7e, 0x05, 0x09, 0x20]
        elif name == "Switch VID only":
            vid_pid = [0x7e, 0x05, 0x08, 0x20]
        elif name == "Switch PID only":
            vid_pid = [0x7f, 0x05, 0x09, 0x20]
        elif name == "8BitDo 3106":
            vid_pid = [0xc8, 0x2d, 0x06, 0x31]
        device = [18, 1, 0, 2, 0, 0, 0, max_packet, *vid_pid, 0, 1, 0, 0, 0, 1]
        config = [9, 2, 9 + len(descriptors), 0, len(descriptors) // 25, 1, 0, 0x80, 50] + descriptors
        ack, nak, stall, status = [0xd2], [0x5a], [0x1e], data_packet(0x4b, [])
        responses = []
        expected = []

        def exchange(transmit, reply=None):
            expected.append(transmit)
            if reply is not None:
                responses.append(reply)

        def setup(address, payload, response=ack):
            exchange([0x80, 0x2d, address, 0xe8 if address else 0x10])
            exchange([0x80, *data_packet(0xc3, payload)], response)

        def read_descriptor(kind, descriptor, retry=False, status_reply=ack):
            request_type = 0x81 if kind == 0x22 else 0x80
            length = 64 if kind == 1 else len(descriptor)
            request = [request_type, 6, 0, kind, 0, 0, length, 0]
            if retry:
                setup(1, request, nak)
            setup(1, request)
            # The host keeps 16 device bytes but ACKs the entire last packet.
            for index in range(0, 16 if kind == 1 else length, max_packet):
                pid = 0x4b if index // max_packet % 2 == 0 else 0xc3
                if retry:
                    exchange(token(0), nak)
                exchange(token(0), data_packet(pid, descriptor[index:index + max_packet]))
                exchange([0x80, 0xd2])
            if retry:
                exchange(token(0, 0xe1))
                exchange([0x80, *status], nak)
            exchange(token(0, 0xe1))
            exchange([0x80, *status], status_reply)

        setup(0, [0, 5, 1, 0, 0, 0, 0, 0])
        exchange([0x80, 0x69, 0, 0x10], status)
        exchange([0x80, 0xd2])
        read_descriptor(1, device)
        read_descriptor(2, config[:18])
        # Fixed string probes, even if the device advertises no strings.
        # Fail each stage independently and still require normal configuration.
        for index in (0, 2, 1, 3):
            lang = [9, 4] if index else [0, 0]
            request = [0x80, 6, index, 3, *lang, 255, 0]
            reply = {0: stall, 2: nak, 1: [], 3: ack}[index]
            if name == "keyboard-only" and reply != ack:
                setup(1, request, reply)
                continue
            setup(1, request)
            if name == "mouse-only" and reply != ack:
                exchange(token(0), reply)
                continue
            if name not in ("keyboard-only", "mouse-only", "8BitDo 3106", "non-boot gamepad"):
                exchange(token(0), stall)
                continue
            payload = [4, 3, 9, 4] if not index else [6, 3, 65, 0, 66, 0]
            exchange(token(0), data_packet(0x4b, payload))
            exchange([0x80, 0xd2])
            exchange(token(0, 0xe1))
            exchange([0x80, *status], reply if name == "non-boot gamepad" else ack)
        setup(1, [0, 9, 1, 0, 0, 0, 0, 0])
        exchange(token(0), status)
        exchange([0x80, 0xd2])

        if name == "8BitDo 3106":
            exchange(token(2, 0xe1))
            exchange([0x80, *data_packet(0xc3, [1, 3, 2])], ack)
            setup(1, [0xc1, 1, 0, 1, 0, 0, 20, 0])
            exchange(token(0), data_packet(0x4b, range(20)))
            exchange([0x80, 0xd2])
            # Retry a busy OUT status before polling the gamepad.
            for reply in (nak, ack):
                exchange(token(0, 0xe1))
                exchange([0x80, *status], reply)
            exchange(token(1), data_packet(0xc3, [0, 20, 1, 0x10] + [0] * 16))
            exchange([0x80, 0xd2])
            write_responses(work, responses)
            log = verify(work, program, expected, name, "+enumerate_device", f"+entry={entry:x}")
            assert re.findall(r"^GAME .*", log, re.M) == ["GAME 0010 1000 00 0000"], log
            print("PASS 8BitDo 3106 vendor OUT status retry and first report")
            continue

        setup(1, [0x21, 0x0a, 0, 0, 0, 0, 0, 0])
        if is_switch:
            exchange(token(0), stall)  # M30 stalls SET_IDLE
        else:
            exchange(token(0), status)
            exchange([0x80, 0xd2])

        # Only 057e:2009 goes directly from SET_IDLE to NO_TIMEOUT.
        if is_switch:
            exchange(token(2, 0xe1))
            exchange([0x80, *data_packet(0xc3, [0x80, 0x04])], ack)
            for index, (payload, _) in enumerate(switch_reports()):
                exchange(token(1), data_packet(0xc3 if index % 2 == 0 else 0x4b, payload))
                exchange([0x80, 0xd2])
        elif name == "report setup STALL":
            setup(1, [0x81, 6, 0, 0x22, 0, 0, 9, 0], stall)
        elif name == "report IN STALL":
            setup(1, [0x81, 6, 0, 0x22, 0, 0, 9, 0])
            exchange(token(0), stall)
        else:
            read_descriptor(0x22, [0] * 9, retry=name == "non-boot gamepad",
                            status_reply=stall if name == "report status STALL" else ack)

        for iface, outcome in protocols:
            setup(1, [0x21, 0x0b, 0, 0, iface, 0, 0, 0], stall if outcome == "setup_stall" else ack)
            if outcome == "setup_stall":
                continue
            if outcome == "ok":
                exchange(token(0), status)
                exchange([0x80, 0xd2])
            elif outcome == "empty_data0":
                exchange(token(0), data_packet(0xc3, []))
                exchange([0x80, 0xd2])
            elif outcome == "status_ack":
                exchange(token(0), ack)
            elif outcome == "status_payload":
                exchange(token(0), data_packet(0x4b, [1]))
            elif outcome == "stall":
                exchange(token(0), stall)
            elif outcome == "timeout":
                exchange(token(0), [])
            else:
                for _ in range(3):
                    exchange(token(0), nak)

        if name == "combo with no matching VID/PID":
            payloads = (
                [2, 0, 4, 0, 0, 0, 0, 0], [],        # valid key, empty mouse
                [0, 0, 5], [1, 6, 0xfe],            # short key, valid mouse
                [1, 0, 7] + [0] * 13, [1],          # receive limit, short mouse
            )
            for endpoint, payload in zip(endpoints, payloads):
                exchange(token(endpoint), data_packet(0xc3, payload))
                exchange([0x80, 0xd2])
            endpoints = endpoints[len(payloads):]
        for endpoint in endpoints:
            exchange(token(endpoint), nak)
        write_responses(work, responses)
        log = verify(work, program, expected, name, "+enumerate_device", f"+entry={entry:x}")
        if is_switch:
            games = [line for line in log.splitlines() if line.startswith("GAME ")]
            assert games == ["GAME " + bits for _, bits in switch_reports()], games
            print(f"PASS {name} initialization and M30 controls")
        if name == "combo with no matching VID/PID":
            reports = [line for line in log.splitlines() if line.startswith("REPORT ")]
            assert reports == ["REPORT 1 02 04 0 00 00", "REPORT 2 00 00 1 06 fe",
                               "REPORT 1 01 07 0 00 00"], reports


def main():
    with tempfile.TemporaryDirectory(prefix="usb-hid-tx-") as directory:
        work = Path(directory)
        for name in ("asukp.py", "ukp.s"):
            shutil.copyfile(ROOT / "rom" / name, work / name)
        run(["python3", "asukp.py"], cwd=work)
        for name in ("ukp.lst", "usb_hid_host_rom.mem"):
            assert (work / name).read_bytes() == (ROOT / "rom" / name).read_bytes(), f"Stale {name}"
        image = [int(value, 16) for value in (work / "usb_hid_host_rom.mem").read_text().splitlines()]
        labels = {name: int(address, 16) for address, name in re.findall(
            r"^(\w{4})\s+([\w.]+):", (work / "ukp.lst").read_text(), re.M)}

        for speed in (0, 1):
            run(["iverilog", "-g2012", "-s", "tx_tb", f"-Ptx_tb.FULL_SPEED={speed}", "-o", "tx.vvp",
                 ROOT / "rtl/ukp.sv", ROOT / "rtl/hid.sv", ROOT / "rtl/usb_hid_host_rom.v", ROOT / "tb/ukp_tx_tb.sv"], cwd=work)
            if speed:
                check_xinput_init(work, image, labels)
                print("PASS X-Input LED and vendor OUT status retries, fallback and first interrupt poll")
            check_transmission(work, image, labels)
            check_set_address(work, image, labels)
            print(f"PASS SET_ADDRESS at FULL_SPEED={speed}")
            check_enumeration(work, image, labels, speed)
            program = image.copy()
            program[:3] = [CALL, labels["doresetwithkeepalive"] >> 3, WAIT]
            write_image(work, program)
            print(run(["vvp", "./tx.vvp", f"+recovery_start={labels['.resetloop2']:x}",
                       "+recovery_end=2"], cwd=work).splitlines()[0])
            print(f"PASS transmit CRCs, device profiles, and fixed boot endpoint fallback, FULL_SPEED={speed}")

        write_image(work, image)
        run(["iverilog", "-g2012", "-s", "composite_report_tb", "-o", "reports.vvp",
             ROOT / "rtl/usb_hid_host.sv", ROOT / "rtl/hid.sv", ROOT / "rtl/ukp.sv",
             ROOT / "rtl/usb_hid_host_rom.v", ROOT / "tb/composite_report_tb.sv"], cwd=work)
        print(run(["vvp", "./reports.vvp"], cwd=work).splitlines()[0])


if __name__ == "__main__":
    main()
