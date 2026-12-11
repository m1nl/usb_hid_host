TOPLEVEL_LANG = verilog

SIM ?= verilator

VERILOG_SOURCES += $(CURDIR)/../rtl/usb_hid_host.sv
VERILOG_SOURCES += $(CURDIR)/../rtl/ukp.sv
VERILOG_SOURCES += $(CURDIR)/../rtl/hid.sv
VERILOG_SOURCES += $(CURDIR)/../rtl/usb_hid_host_rom.v
VERILOG_SOURCES += $(CURDIR)/usb_hid_host_tb_top.v

CUSTOM_COMPILE_DEPS += $(CURDIR)/../rom/usb_hid_host_rom.mem

COCOTB_TOPLEVEL = usb_hid_host_tb_top

COCOTB_TEST_MODULES = test_usb_hid_host

EXTRA_ARGS += --trace --trace-structs
EXTRA_ARGS += -Wno-fatal

include $(shell cocotb-config --makefiles)/Makefile.sim

clean::
	rm -rf __pycache__
	rm -rf results.xml
	rm -rf sim_build
	rm -f *.vcd
	rm -f *.fst
	rm -f dump.fst
