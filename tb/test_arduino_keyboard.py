#!/usr/bin/env python3
"""Verify keyboard classification, report handling and gamepad profiles with Icarus."""
from pathlib import Path
import re
import subprocess
import tempfile


ROM_SIZE = 2048


def main():
    root = Path(__file__).resolve().parents[1]
    rom = root / "rom"
    listing = (rom / "ukp.lst").read_text()
    labels = {
        label: int(address, 16)
        for address, label in re.findall(
            r"^([0-9a-f]{4})\s+([.a-zA-Z_][a-zA-Z_0-9]*):", listing, re.MULTILINE
        )
    }

    with tempfile.TemporaryDirectory(prefix="usb-arduino-keyboard-") as directory:
        work = Path(directory)
        image = (rom / "usb_hid_host_rom.mem").read_text().splitlines()
        if len(image) > ROM_SIZE:
            raise RuntimeError(f"ROM overflow: {len(image)} entries")
        padding = ["00"] * (ROM_SIZE - len(image))
        (work / "usb_hid_host_rom.mem").write_text("\n".join(image + padding) + "\n")
        for enabled in (1, 0):
            executable = work / f"keyboard-{enabled}"
            subprocess.run([
                "iverilog", "-g2012", "-s", "test",
                f"-Ptest.KEYBOARD_SUPPORT={enabled}",
                f"-Ptest.CLASSIFY={labels['.classify']}",
                f"-Ptest.CLASSIFIED={labels['.continue']}",
                f"-Ptest.POLL={labels['in1x']}",
                f"-Ptest.CONFIGURE_GAMEPAD={labels['configure_gamepad']}",
                "-o", str(executable),
                str(root / "rtl/usb_hid_host.sv"),
                str(root / "rtl/ukp.sv"),
                str(root / "rtl/hid.sv"),
                str(root / "rtl/usb_hid_host_rom.v"),
                str(root / "tb/arduino_keyboard_tb.v"),
            ], cwd=work, check=True)
            subprocess.run(["vvp", str(executable)], cwd=work, check=True)


if __name__ == "__main__":
    main()
