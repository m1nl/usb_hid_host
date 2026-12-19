#!/usr/bin/env python3
"""Verify the host's port metadata and configurable ROM with Icarus Verilog."""

from pathlib import Path
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
SOURCES = [
    ROOT / "tb/port_metadata_tb.sv",
    ROOT / "rtl/usb_hid_host.sv",
    ROOT / "rtl/usb_hid_host_rom.v",
    ROOT / "rtl/ukp.sv",
    ROOT / "rtl/hid.sv",
]


def main():
    with tempfile.TemporaryDirectory(prefix="usb-port-metadata-") as directory:
        work = Path(directory)
        (work / "other").mkdir()
        (work / "usb_hid_host_rom.mem").write_text("5a\n" + "00\n" * 2047)
        (work / "other/ukp.mem").write_text("c3\n" + "00\n" * 2047)
        for options in ([], ["-DALTERNATE_ROM"], ["-Pport_metadata_tb.SWAP_AB_XY=1"]):
            subprocess.run(
                ["iverilog", "-g2012", "-s", "port_metadata_tb", *options,
                 "-o", "metadata.vvp", *SOURCES],
                cwd=work, check=True,
            )
            subprocess.run(["vvp", "metadata.vvp"], cwd=work, check=True)


if __name__ == "__main__":
    main()
