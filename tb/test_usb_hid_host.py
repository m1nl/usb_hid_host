import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, ReadOnly, RisingEdge

from usb_line_driver import UsbLineDriver


ACK = b"\xd2"
STALL = b"\x1e"
DATA0 = 0xC3
DATA1 = 0x4B
SETUP = 0x2D
OUT = 0xE1
IN = 0x69
SOF = 0xA5

DEVICE_DESCRIPTOR = bytes.fromhex("12 01 00 02 00 00 00 40 c8 2d 78 56 00 01 01 02 00 01")
CONFIG_DESCRIPTOR = (
    bytes.fromhex("09 02 22 00 01 01 00 a0 32")  # Configuration
    + bytes.fromhex("09 04 00 00 01 03 01 01 00")  # HID boot keyboard interface
    + bytes.fromhex("09 21 11 01 00 01 22 3f 00")  # HID descriptor
    + bytes.fromhex("07 05 81 03 08 00 0a")  # Interrupt IN endpoint 1
)
REPORT_DESCRIPTOR = bytes.fromhex("05 01 09 06 a1 01 05 07 19")  # First nine bytes requested
KEYBOARD_REPORT = bytes.fromhex("02 00 04 00 00 00 00 00")  # Left Shift + A

# 8BitDo M30 2.4G receiver with the pad off (045e:028e).
M30_DEVICE = bytes.fromhex("12 01 00 02 ff ff ff 40 5e 04 8e 02 14 01 01 02 03 01")
M30_CONFIG = bytes.fromhex("09 02 8b 00 04 01 00 a0 fa 09 04 00 00 02 ff 5d 01 00")
M30_REPORT = bytes.fromhex("00 14 00 00 00 00 80 00 7f 00 80 00 7f 00 00 00 00 00 00 00")


def data_packet(pid, payload=b""):
    crc = 0xFFFF
    for byte in payload:
        crc ^= byte
        for _ in range(8):
            crc = (crc >> 1) ^ (0xA001 if crc & 1 else 0)
    return bytes([pid]) + payload + (crc ^ 0xFFFF).to_bytes(2, "little")


def token(pid, address, endpoint=0):
    field = address | (endpoint << 7)
    crc = 0x1F
    for bit in range(11):
        feedback = (crc ^ (field >> bit)) & 1
        crc = (crc >> 1) ^ (0x14 if feedback else 0)
    return bytes([pid]) + (field | ((crc ^ 0x1F) << 11)).to_bytes(2, "little")


class UsbDevice:
    def __init__(self, usb):
        self.usb = usb

    async def exchange(self, expected, reply=None):
        packet = await self.usb.receive_packet()
        while packet[0] == SOF:
            packet = await self.usb.receive_packet()
        assert packet == expected, f"Expected {expected.hex(' ')}, got {packet.hex(' ')}"
        if reply is not None:
            await self.usb.send_packet(reply)

    async def setup(self, address, request, reply=ACK):
        await self.exchange(token(SETUP, address))
        await self.exchange(data_packet(DATA0, bytes(request)), reply)

    async def read_descriptor(self, request_type, descriptor_type, payload):
        length = 64 if descriptor_type == 1 else len(payload)
        await self.setup(1, [request_type, 6, 0, descriptor_type, 0, 0, length, 0])
        await self.exchange(token(IN, 1), data_packet(DATA1, payload))
        await self.exchange(ACK)
        await self.exchange(token(OUT, 1))
        await self.exchange(data_packet(DATA1), ACK)

    async def read_string(self, index, payload):
        lang = [9, 4] if index else [0, 0]
        await self.setup(1, [0x80, 6, index, 3, *lang, 255, 0])
        if payload is None:
            await self.exchange(token(IN, 1), STALL)
            return
        before = int(self.usb.dut.dbg_hid_report.value)
        await self.exchange(token(IN, 1), data_packet(DATA1, payload))
        await self.exchange(ACK)
        assert int(self.usb.dut.dbg_hid_report.value) == before
        await self.exchange(token(OUT, 1))
        await self.exchange(data_packet(DATA1), ACK)

    async def control_write(self, address, request):
        await self.setup(address, request)
        await self.exchange(token(IN, address), data_packet(DATA1))
        await self.exchange(ACK)

    async def enumerate_device(self, probe, device, config):
        await self.setup(0, [0x80, 6, 0, 1, 0, 0, 64, 0])
        await self.exchange(token(IN, 0), data_packet(DATA1, probe))
        await self.exchange(ACK)
        # A second reset must follow the first probe packet, even for a ZLP.
        await RisingEdge(self.usb.dut.usb_oe)
        for _ in range(4):
            await self.usb.bit_times(1)
            assert self.usb.dut.usb_oe.value and self.usb.sample() == self.usb.SE0
        await self.control_write(0, [0, 5, 1, 0, 0, 0, 0, 0])  # SET_ADDRESS
        await self.read_descriptor(0x80, 1, device)
        await self.read_descriptor(0x80, 2, config[:18])
        await self.read_string(0, bytes.fromhex("04 03 09 04"))
        await self.read_string(2, bytes([44, 3]) + "8BitDo Pro 3 Wireless".encode("utf-16le"))
        await self.read_string(1, bytes([14, 3]) + "8BitDo".encode("utf-16le"))
        serial = bytes([10, 3]) + "1234".encode("utf-16le") if device[16] else None
        await self.read_string(3, serial)
        await self.control_write(1, [0, 9, 1, 0, 0, 0, 0, 0])  # SET_CONFIGURATION


async def check_report(dut, report_type):
    await RisingEdge(dut.full_report)
    await ReadOnly()
    assert int(dut.typ.value) == report_type
    assert int(dut.report_port.value) == 0
    assert int(dut.port_connected.value) == 0b01
    assert int(dut.connerr.value) == 0
    if report_type == 1:
        assert int(dut.key_modifiers.value) == KEYBOARD_REPORT[0]
        assert int(dut.key_0.value) == KEYBOARD_REPORT[2]


async def start_host(dut):
    usb = UsbLineDriver(dut)
    dut.reset.value = 1
    usb.drive(usb.J)
    cocotb.start_soon(Clock(dut.clk, 16666, unit="ps").start())
    await ClockCycles(dut.clk, 10, rising=False)
    dut.reset.value = 0
    await FallingEdge(dut.clk)
    assert int(dut.typ.value) == 0
    return UsbDevice(usb)


@cocotb.test(timeout_time=3, timeout_unit="ms")
async def test_usb_hid_host_keyboard(dut):
    keyboard = await start_host(dut)
    await keyboard.enumerate_device(DEVICE_DESCRIPTOR, DEVICE_DESCRIPTOR, CONFIG_DESCRIPTOR)
    await keyboard.control_write(1, [0x21, 0x0A, 0, 0, 0, 0, 0, 0])  # SET_IDLE
    await keyboard.read_descriptor(0x81, 0x22, REPORT_DESCRIPTOR)
    await keyboard.control_write(1, [0x21, 0x0B, 0, 0, 0, 0, 0, 0])  # SET_PROTOCOL (boot)
    await keyboard.setup(1, [0x21, 0x0B, 0, 0, 1, 0, 0, 0], STALL)  # No mouse interface

    report = cocotb.start_soon(check_report(dut, 1))
    await keyboard.exchange(token(IN, 1, endpoint=1), data_packet(DATA0, KEYBOARD_REPORT))
    await keyboard.exchange(ACK)
    await report


@cocotb.test(timeout_time=3, timeout_unit="ms")
async def test_m30_empty_probe(dut):
    pad = await start_host(dut)
    await pad.enumerate_device(b"", M30_DEVICE, M30_CONFIG)
    await pad.exchange(token(OUT, 1, endpoint=2))
    await pad.exchange(data_packet(DATA0, bytes([1, 3, 2])), ACK)
    await pad.setup(1, [0xc1, 1, 0, 1, 0, 0, 20, 0])
    await pad.exchange(token(IN, 1), STALL)
    report = cocotb.start_soon(check_report(dut, 3))
    await pad.exchange(token(IN, 1, endpoint=1), data_packet(DATA0, M30_REPORT))
    await pad.exchange(ACK)
    await report
