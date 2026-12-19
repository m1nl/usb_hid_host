Run the transmit and composite report regressions from the repository root with
`python3 tb/test_ukp_tx.py`. The runner requires Icarus Verilog and checks CRC5,
SET_PROTOCOL CRC16, reset recovery timing, fixed boot-combo polling, and keyboard
fallback when mouse setup fails. It also checks keyboard and mouse releases on
disconnect.

Run `python3 tb/test_arduino_keyboard.py` to check Arduino/SparkFun report
handling and microcode selection of gamepad profiles and masks.
`python3 tb/test_port_metadata.py` checks that the two ports can use different
gamepad profiles at the same time.

Run the cocotb device tests with Verilator from the repository root.

```sh
python3 -m venv venv
source venv/bin/activate
python -m pip install -r tb/requirements.txt
make -C tb
```

The keyboard test enumerates a full-speed boot keyboard on port 0 and checks
the first report for keyboard type (`typ == 1`), Left Shift, and A. The M30
test returns an empty first probe packet, then checks the second reset,
addressed descriptor reads, vendor IN STALL and first gamepad report.
Open `tb/dump.vcd` in GTKWave to inspect the bus and decoded outputs.
