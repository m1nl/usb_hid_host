VERILOG_SOURCES := $(wildcard *.v) $(wildcard *.sv) \
		   ../../rtl/usb_hid_host.sv \
		   ../../rtl/ukp.sv \
		   ../../rtl/hid.sv \
		   ../../rtl/usb_hid_host_rom.v
OUTPUT := bitstream
PACKAGE := CABGA256
FPGA_SIZE := 25k

all: debug

%.json: $(VERILOG_SOURCES)
	rm -f $(OUTPUT).bit $(OUTPUT).config $(OUTPUT).json
	yosys >synth.log -p 'scratchpad -copy abc9.script.flow3 abc9.script; synth_ecp5 -abc9 -top top -json $@' $^

%.config: %.json icepi-zero.lpf
	nextpnr-ecp5 2>pnr.log -r --$(FPGA_SIZE) --package $(PACKAGE) --lpf icepi-zero.lpf --json $< --textcfg $@ # 2> log.txt
	grep Warn synth.log pnr.log
	# cat log.txt | grep Device -A 28

%.bit: %.config
	ecppack $< $@

build: $(OUTPUT).bit

debug: build
	openFPGALoader -b icepi-zero $(OUTPUT).bit

install: build
	openFPGALoader -b icepi-zero $(OUTPUT).bit --write-flash

install-bitstream:
	openFPGALoader -b icepi-zero $(OUTPUT).bit --write-flash

lint:
	verilator --lint-only -Wall -Wno-DECLFILENAME -Wno-WIDTHEXPAND $(VERILOG_SOURCES)

help:
	echo "Usage: make [option]"
	echo "Options:"
	echo "- install: install to flash"
	echo "- debug: install to chip's temp memory (bitstream lost on power loss)"
	echo "- build: builds the bitstream"
	echo "- clean: delete all temparary files"

clean:
	rm -f $(OUTPUT).bit $(OUTPUT).config $(OUTPUT).json

.PHONY: build clean install
