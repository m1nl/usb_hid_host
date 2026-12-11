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

DEVICE_DESCRIPTOR = bytes.fromhex("12 01 00 02 00 00 00 40 c8 2d 78 56 00 01 01 02 03 01")
CONFIG_DESCRIPTOR = (
    bytes.fromhex("09 02 22 00 01 01 00 a0 32")  # Configuration
    + bytes.fromhex("09 04 00 00 01 03 01 01 00")  # HID boot keyboard interface
    + bytes.fromhex("09 21 11 01 00 01 22 3f 00")  # HID descriptor
    + bytes.fromhex("07 05 81 03 08 00 0a")  # Interrupt IN endpoint 1
)
REPORT_DESCRIPTOR = bytes.fromhex("05 01 09 06 a1 01 05 07 19")  # First nine bytes requested
KEYBOARD_REPORT = bytes.fromhex("02 00 04 00 00 00 00 00")  # Left Shift + A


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


class BootKeyboard:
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

    async def read_descriptor(self, address, request_type, descriptor_type, payload):
        await self.setup(address, [request_type, 6, 0, descriptor_type, 0, 0, len(payload), 0])
        await self.exchange(token(IN, address), data_packet(DATA1, payload))
        await self.exchange(ACK)
        await self.exchange(token(OUT, address))
        await self.exchange(data_packet(DATA1), ACK)

    async def control_write(self, address, request):
        await self.setup(address, request)
        await self.exchange(token(IN, address), data_packet(DATA1))
        await self.exchange(ACK)


async def check_keyboard_report(dut):
    await RisingEdge(dut.full_report)
    await ReadOnly()
    assert int(dut.typ.value) == 1, "Expected keyboard type"
    assert int(dut.report_port.value) == 0
    assert int(dut.port_connected.value) == 0b01
    assert int(dut.connerr.value) == 0
    assert int(dut.key_modifiers.value) == KEYBOARD_REPORT[0]
    assert int(dut.key_0.value) == KEYBOARD_REPORT[2]


@cocotb.test(timeout_time=3, timeout_unit="ms")
async def test_usb_hid_host_keyboard(dut):
    usb = UsbLineDriver(dut)
    keyboard = BootKeyboard(usb)
    dut.reset.value = 1
    usb.drive(usb.J)
    cocotb.start_soon(Clock(dut.clk, 16666, unit="ps").start())
    await ClockCycles(dut.clk, 10, rising=False)
    dut.reset.value = 0
    await FallingEdge(dut.clk)
    assert int(dut.typ.value) == 0

    await keyboard.read_descriptor(0, 0x80, 1, DEVICE_DESCRIPTOR[:16])
    await keyboard.read_descriptor(0, 0x80, 2, CONFIG_DESCRIPTOR[:18])
    await keyboard.control_write(0, [0, 5, 1, 0, 0, 0, 0, 0])  # SET_ADDRESS
    await keyboard.control_write(1, [0, 9, 1, 0, 0, 0, 0, 0])  # SET_CONFIGURATION
    await keyboard.control_write(1, [0x21, 0x0A, 0, 0, 0, 0, 0, 0])  # SET_IDLE
    await keyboard.read_descriptor(1, 0x81, 0x22, REPORT_DESCRIPTOR)
    await keyboard.control_write(1, [0x21, 0x0B, 0, 0, 0, 0, 0, 0])  # SET_PROTOCOL (boot)
    await keyboard.setup(1, [0x21, 0x0B, 0, 0, 1, 0, 0, 0], STALL)  # No mouse interface

    report = cocotb.start_soon(check_keyboard_report(dut))
    await keyboard.exchange(token(IN, 1, endpoint=1), data_packet(DATA0, KEYBOARD_REPORT))
    await keyboard.exchange(ACK)
    await report
