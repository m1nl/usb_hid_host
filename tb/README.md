Run the transmit and composite report regressions from the repository root with
`python3 tb/test_ukp_tx.py`. The runner requires Icarus Verilog and checks CRC5,
SET_PROTOCOL CRC16, reset recovery timing, fixed boot-combo polling, and keyboard
fallback when mouse setup fails. It also checks keyboard and mouse releases on
disconnect.

1. Create python venv

`# python -m venv venv`

2. Activate venv

`# source venv/bin/activate`

3. Install dependencies

`# pip install -r requirements.txt`

4. Run `make`

`# make`

5. Open `dump.gtkw` file with `gtkwave`
