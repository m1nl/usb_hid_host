from cocotb.triggers import ClockCycles, FallingEdge


class UsbLineDriver:
    """Send and receive full-speed USB packets on the port 0 test lines."""

    BIT_CYCLES = 5  # 60 MHz host clock, 12 Mbit/s USB
    J = (1, 0)
    K = (0, 1)
    SE0 = (0, 0)
    SYNC = 0x80
    SOF = 0xA5

    def __init__(self, dut):
        self.dut = dut
        self.clk = dut.clk

    def drive(self, state):
        self.dut.usb_dp_i.value, self.dut.usb_dm_i.value = state

    def sample(self):
        return int(self.dut.usb_dp_o.value), int(self.dut.usb_dm_o.value)

    def bit_times(self, count):
        return ClockCycles(self.clk, count * self.BIT_CYCLES, rising=False)

    async def send_packet(self, packet):
        """Drive SYNC, NRZI data with bit stuffing, and EOP."""
        # Allow UKP to enter receive mode after the host releases the bus.
        await self.bit_times(2)
        state = self.J
        ones = 0
        for byte in bytes([self.SYNC]) + packet:
            for i in range(8):
                if ones == 6:
                    state = self.K if state == self.J else self.J
                    self.drive(state)
                    await self.bit_times(1)
                    ones = 0
                if byte & (1 << i):
                    ones += 1
                else:
                    state = self.K if state == self.J else self.J
                    ones = 0
                self.drive(state)
                await self.bit_times(1)
        if ones == 6:
            self.drive(self.K if state == self.J else self.J)
            await self.bit_times(1)
        self.drive(self.SE0)
        await self.bit_times(2)
        self.drive(self.J)
        await self.bit_times(1)

    async def receive_packet(self):
        """Decode the next host packet, returning the PID through the CRC."""
        while not (self.dut.usb_oe.value and self.sample() in (self.J, self.K)):
            await FallingEdge(self.clk)
        await ClockCycles(self.clk, self.BIT_CYCLES // 2, rising=False)

        # SYNC starts with a transition. UKP's first bit after reset can be J
        # because its transmit state still holds SE0, so use relative polarity.
        previous = self.K if self.sample() == self.J else self.J
        packet = bytearray()
        byte = count = ones = 0
        while (state := self.sample()) != self.SE0:
            assert self.dut.usb_oe.value and state in (self.J, self.K)
            bit = state == previous
            previous = state
            if ones == 6:
                assert not bit, "Missing stuffed bit in host packet"
                ones = 0
            else:
                ones = ones + 1 if bit else 0
                byte |= bit << count
                count += 1
                if count == 8:
                    packet.append(byte)
                    byte = count = 0
            await self.bit_times(1)

        assert len(packet) >= 2 and packet[0] == self.SYNC, packet.hex(" ")
        # The core can hold the final SOF bit for an extra bit time before SE0.
        assert count == 0 or (len(packet) == 4 and packet[1] == self.SOF and count == 1 and byte == 1), packet.hex(" ")
        while self.dut.usb_oe.value:
            await FallingEdge(self.clk)
        return bytes(packet[1:])
