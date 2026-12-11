#!/usr/bin/env python3
"""Run control-read status, address recovery, and microcode patch regressions."""

from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


ROM_SIZE = 2048


def main():
    root = Path(__file__).resolve().parents[1]
    rom = root / "rom"
    with tempfile.TemporaryDirectory(prefix="usb-control-read-") as directory:
        work = Path(directory)
        for name in ("asukp.py", "ukp.s"):
            shutil.copyfile(rom / name, work / name)
        subprocess.run(
            [sys.executable, "asukp.py"], cwd=work, check=True,
            stdout=subprocess.DEVNULL,
        )
        for name in ("ukp.lst", "usb_hid_host_rom.mem"):
            if (work / name).read_bytes() != (rom / name).read_bytes():
                raise RuntimeError(f"rom/{name} needs regeneration")
        image = (work / "usb_hid_host_rom.mem").read_text().splitlines()
        if (work / "usb_hid_host_rom.bin").read_bytes() != bytes(int(byte, 16) for byte in image):
            raise RuntimeError("Raw ROM image differs from the hex image")
        if len(image) > ROM_SIZE:
            raise RuntimeError(f"ROM overflow: {len(image)} entries")
        print(f"ROM: {len(image)}/{ROM_SIZE} entries", flush=True)
        labels = {
            label: int(address, 16)
            for address, label in re.findall(
                r"^([0-9a-f]{4})\s+([a-zA-Z_][a-zA-Z_0-9]*):",
                (work / "ukp.lst").read_text(), re.MULTILINE,
            )
        }
        # Fill unused addresses only in the temporary simulation image, avoiding
        # readmemh warnings from the fixed-size ROM wrapper.
        with (work / "usb_hid_host_rom.mem").open("a") as output:
            output.write("00\n" * (ROM_SIZE - len(image)))
        for speed in (1, 0):
            for address in (0, 1):
                executable = work / f"status-{speed}-{address}"
                subprocess.run([
                    "iverilog", "-g2012", "-s", "test",
                    f"-Ptest.FULL_SPEED={speed}",
                    f"-Ptest.ENTRY={labels[f'status_read{address}0']}",
                    f"-Ptest.DEVICE_ADDRESS={address}",
                    f"-Ptest.ERROR={labels['connerr']}",
                    # Observe this in-range PC before its opcode executes.
                    f"-Ptest.RETURN={ROM_SIZE - 1}",
                    "-o", str(executable),
                    str(root / "rtl/ukp.sv"),
                    str(root / "rtl/usb_hid_host_rom.v"),
                    str(root / "tb/control_read_status_tb.v"),
                ], check=True)
                subprocess.run(["vvp", str(executable)], cwd=work, check=True)
            executable = work / f"address-recovery-{speed}"
            subprocess.run([
                "iverilog", "-g2012", "-s", "test",
                f"-Ptest.FULL_SPEED={speed}",
                f"-Ptest.ENTRY={labels['address_recovery']}",
                "-o", str(executable),
                str(root / "rtl/ukp.sv"),
                str(root / "rtl/usb_hid_host_rom.v"),
                str(root / "tb/address_recovery_tb.v"),
            ], check=True)
            subprocess.run(["vvp", str(executable)], cwd=work, check=True)

        patch_executable = work / "dual-rom-patch"
        subprocess.run([
            "iverilog", "-g2012", "-s", "dual_rom_patch_tb", "-o", str(patch_executable),
            str(root / "rtl/usb_hid_host.sv"), str(root / "rtl/ukp.sv"),
            str(root / "rtl/hid.sv"), str(root / "rtl/usb_hid_host_dual_rom.v"),
            str(root / "tb/dual_rom_patch_tb.sv"),
        ], check=True)
        subprocess.run(["vvp", str(patch_executable)], cwd=work, check=True)


if __name__ == "__main__":
    main()
