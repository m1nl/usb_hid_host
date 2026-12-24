; ---------------------------------------------------------------------------
; Copyright 2023 nand2mario
; Copyright 2026 Mateusz Nalewajski
;
; Licensed under the Apache License, Version 2.0 (the "License");
; you may not use this file except in compliance with the License.
; You may obtain a copy of the License at
;
;     http://www.apache.org/licenses/LICENSE-2.0
;
; Unless required by applicable law or agreed to in writing, software
; distributed under the License is distributed on an "AS IS" BASIS,
; WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
; See the License for the specific language governing permissions and
; limitations under the License.
;
; SPDX-License-Identifier: Apache-2.0
; ---------------------------------------------------------------------------

cstart:
; ---- start with high impedance
    hiz

; ---- set interrupt transfer interval
	call getpollinterval

cstart2:
	nextport
    wait

    bc connected

-- disconnected:
	settype 0
	setconnect 0           ; disconnected, reset watchdog
    be cstart
; ---- wait 200ms after device attached

    ldi 200
.disconnectedwait:
    call waitwithkeepalive
    call waitwithkeepalive
    dec
    bnz .disconnectedwait
    call doresetwithkeepalive

; Probe at address 0. ACK just the first packet, even if empty, then reset.
    call setup_frame00
    call get_device
    ldi 128
    start
    call frame
    call in00
    call rcvdt2
    bnak connerr
    bstall connerr
    call sendack
    call doresetwithkeepalive
    bjmp initialise


; Reset one port while keeping the other supplied with SoF / keepalive
doresetwithkeepalive:
	out4 0x00
	ldi 20
.resetloop1:
	call waitwithkeepalive ; Must call once per port
	call waitwithkeepalive
	dec
	bnz .resetloop1

	hiz

	ldi 40
.resetloop2:
	call frame
	dec
	bnz .resetloop2
	ret

waitwithkeepalive:
	nextport
	wait
	bc sof
	ret

enumerate:
; ---- enumeration sequence

; GET_DESCRIPTOR (Device, 0)
    call setup_frame10
    call get_device
    ldi 128               ; keep the first 16 bytes of the descriptor
    start                 ; mark start of read transaction

; IN(1,0), ACK(), device descriptor
    call read_descriptor10
; the buffer wraps, start reading from byte 8
    save 0 0              ; idVendor lsb
    save 1 1              ; idVendor msb
    save 2 2              ; idProduct lsb
    save 3 3              ; idProduct msb
    call status_read10    ; complete control read after saving descriptor bytes

; GET_DESCRIPTOR (Configuration, 0)
    call setup_frame10
    call get_config
    ldi 144               ; receive up to 18 bytes of data from device
    start                 ; mark start of read transaction

; IN(1,0), ACK(), configuration descriptor
    call read_descriptor10
; the buffer wraps, start reading from byte 14
;    save 4 6               ; interface class
;    save 5 7               ; interface sub-class
;    save 6 0               ; interface protocol
; (instead of saving these permanently, we save them one at a time to reg 4, then load and compare.)

; Figure out the HID type, if any
.classify:
    save 4 6               ; interface class
	settype 0x0 ; clear the type to start with
	load 4
    save 4 7               ; prepare interface sub-class
	sub 0x02
	bz .typearduino
	sub 0x01	; first byte is 0x03?
	bz .type03
	sub 0xfc    ; first byte is 0xff?
	; if the device is unsupported or DFU, go to start to make it timeout
	bnz cstart

;  If we have {8'hff, 8'h5d, 8'h01} or {8'hff, 8'h5d, 8'h81} we have a gamepad using x_input mode.
	load 4
    save 4 0               ; interface protocol
	sub 0x5d
	bnz .continue
	load 4
	sub 1
	bz .isxinput
	sub 0x80
	bnz .continue
.isxinput:
	settype 0x7  ;  Gamepad with x_input
	bjmp .continue

.type03:
;    {8'h03, 8'h01, 8'h01}: if (KEYBOARD_SUPPORT) typ_next = 1;  // keyboard
;    {8'h03, 8'h01, 8'hzz}: if (MOUSE_SUPPORT)    typ_next = 2;  // mouse
;    {8'h03, 8'hzz, 8'hzz}: if (GAME_SUPPORT)     typ_next = 3;  // other (incl. 8BitDo, D-Input)
	load 4
    save 4 0               ; interface protocol
	sub 1
	bnz .gamepad
	load 4
	sub 1
	bnz .mouse
	settype 0x01 ; regular keyboard
	bjmp .continue

.mouse:
	settype 0x02 ; mouse
	bjmp .continue

.gamepad:
	settype 0x03 ; regular gamepad
	bjmp .continue

.typearduino:
; Detect the standard CDC + Keyboard layout for Arduino and SparkFun VIDs.
	load 4
	save 4 0
	bnz .continue
	load 4
	bnz .continue
	load 1
	sub 0x23
	bnz	.typearduino2
	load 0
	sub 0x41
	bnz .continue
	bjmp .arduino_keyboard

.typearduino2:
	load 1
	sub 0x1b
	bnz	.continue
	load 0
	sub 0x4f
	bnz .continue
.arduino_keyboard:
    settype 0x05
    ldi 0xfe
    save 6 0
    ldi 0x01
    save 7 0

.continue:
    call status_read10    ; finish the configuration descriptor read
; if the device is unsupported or DFU, go to start to make it timeout
    load 5
    bz cstart

; ---- initialization sequence
    bjmp device_strings

initialise:
; SET_ADDRESS (0, 1)
    call setup_frame00
    call set_address
    bnak connerr          ; retry enumeration if SETUP failed
    bstall connerr

; Stay at address zero until the device returns an empty status packet.
wait_set_address:
    call frame
    call in00
    ldi 64
    call rcv_status
    bnak wait_set_address ; check NAK before the empty-packet failure flag
    bstall connerr        ; STALL, timeout or malformed status: do not ACK
    call sendack

; Three frames including descriptor setup_frame10 span six half-ms boundaries.
; Even a partial first slot leaves at least 2.5 ms after the status ACK.
address_recovery:
    call frame
    call frame

    bjmp enumerate

; Linux order before SET_CONFIGURATION. Probe fixed 8BitDo string indexes
; on every device. Missing strings are harmless. Discard all string data.
device_strings:
    call setup_frame10
    ldi 0                 ; supported languages
    call string_request
    outb 0xd4             ; CRC16
    outb 0x64
    call string_reply

    call setup_frame10
    ldi 2                 ; product
    call string_request
    outb 0x97             ; CRC16
    outb 0xdb
    call string_reply

    call setup_frame10
    ldi 1                 ; manufacturer
    call string_request
    outb 0x97             ; CRC16
    outb 0xe8
    call string_reply

    call setup_frame10
    ldi 3                 ; serial number
    call string_request
    outb 0x96             ; CRC16
    outb 0x0a
    call string_reply

do_config:
; SET_CONFIGURATION (1, 1)
    call setup_frame10
    call set_config

; IN(1,0), ACK()
    ldi 64
    call control_in10
    bstall connerr        ; mandatory configuration request
    call configure_gamepad

; skip HID initialization for Xbox 360-compatbile controllers
    load 5
    sub 0x7 ; gamepad with xinput?
    bz xinput_init

; SET_IDLE (1, 0)
    call setup_frame10
    call set_idle

; IN(1,0), ACK()
    ldi 64
    call control_in10

; Only the Switch Pro gamepad profile bypasses the HID report probe.
    load 5
    sub 3
    bz check_switch

; Probe the first nine bytes on other HID devices.
; Retry the current stage on NAK. STALL or timeout skips the rest.
setup_hid_report:
    call setup_frame10
    call get_hid_report
    bnak setup_hid_report
    bstall get_hid_report_ready
    ldi 72                ; receive 9 bytes of data from device
    start                 ; mark start of read transaction
read_get_hid_report:
    call control_in10
    bstall get_hid_report_ready
    bnz read_get_hid_report
hid_report_status:
    call frame
    call status_out10
    bnak hid_report_status
get_hid_report_ready:
    load 5
    sub 3
    bz init_finished      ; non-boot gamepads skip SET_PROTOCOL

; SET_PROTOCOL(boot), interface 0.
    call setup_frame10
    ldi 0
    call set_protocol

; IN(1,0), ACK()
    ldi 64
    call control_in10

; Try the conventional mouse interface after initializing a boot keyboard.
; A failed probe leaves endpoint 1 active as a keyboard.
    bstall init_finished
    load 5
    sub 1
    bnz init_finished
    call legacy_composite  ; keep the TMK report mask and Pi-top media polling
    bz init_finished
    call setup_frame10
    ldi 1
    call set_protocol
    bnak init_finished
    bstall init_finished
    ldi 3
    call boot_mouse_status
    bnak init_finished
    bstall init_finished
    settype 4             ; boot combo, idle between poll pairs
    bjmp init_finished

xinput_init:
; huge thanks to Jakob
; ref: https://jakob.space/blog/sorry-guys-i-have-to-troubleshoot-my-usb-drivers-before-i-can-play.html
; Retry the LED command while busy. STALL or timeout skips to the vendor request.
    call frame
    call out1x
    call xinput_led
    bnak xinput_init

; some third-party controllers Xbox 360-style controllers
; require this message to finish initialization
; ref: linux/drivers/input/joystick/xpad.c
; XINPUT_INIT (1)
    call setup_frame10
    call xinput_magic
    bstall init_finished  ; optional SETUP stalled or timed out
    bnak init_finished    ; skip the data stage unless SETUP succeeded
    ldi 160               ; receive 20 bytes of data from device

; IN(1,0), ACK() - read but ignore contents
read_xinput_magic:
    start                 ; discard each packet, keeping the remaining count in W
    call control_in10
    bstall init_finished
    bnz read_xinput_magic

; Retry the optional OUT status while busy. STALL or timeout still allows polling.
xinput_status:
    call frame
    call status_out10
    bnak xinput_status

; ---- initialization finished
init_finished:
    setconnect 1          ; connected
    bjmp cstart

; ---- interrupt polling
connected:
    call sof
    dec
    bnz cstart2
    load 5
    sub 4
    bz poll_boot_combo
    start                 ; mark start of read transaction
    call in1x
    ldi 128
    call rcvdt2
    bnak cstart
    bstall cstart
    call sendack
    bjmp cstart

; Use the ordinary type while each report is decoded. Type 4 remembers
; that both endpoints are enabled while the shared sequencer is elsewhere.
poll_boot_combo:
    settype 1
    start
    ldi 1
    call in1x_selected
    call read_interrupt
    settype 2
    start
    ldi 2
    call in1x_selected
    call read_interrupt
    settype 4
    bjmp cstart

read_interrupt:
    ldi 128               ; receive up to 16 bytes of HID report
    in
interrupt_eop:
    hiz
    be interrupt_eop
    hiz
    bnak interrupt_done
    bstall interrupt_done
    bjmp sendack
interrupt_done:
    ret

; ---- disconnect and jump start
connerr:
    setconnect 0          ; disconnected
    settype 0
    bjmp cstart

; OUT status stage for control reads made before SET_ADDRESS.
; Descriptor bytes must be saved first: receiving can change the report buffer.
; Keep calls at most two deep, matching the UKP return stack.
status_read00:
    call frame
    outb 0x80             ; SYNC
    outb 0xe1             ; PID=OUT
    outb 0x00             ; ADDR:ENDP=0:0
    outb 0x10             ; + CRC5
    out4 0x03             ; EOP
    hiz
    call status_zlp
    bnak status_read00    ; busy: retry the same DATA1 status transaction
    bstall connerr        ; STALL or receive timeout: restart enumeration
    ret

status_read10:
    call frame
    call status_out10
    bnak status_read10    ; busy: retry the same DATA1 status transaction
    bstall connerr        ; STALL or receive timeout: restart enumeration
    ret

status_out10:
    outb 0x80             ; SYNC
    outb 0xe1             ; PID=OUT
    outb 0x01             ; ADDR:ENDP=1:0
    outb 0xe8             ; + CRC5
    out4 0x03             ; EOP
    hiz
    bjmp status_zlp       ; return the handshake flags to the caller

get_device:               ; request device descriptor
    outb 0x80             ; SYNC
    outb 0xc3             ; PID=DATA0
    outb 0x80             ; bmRequestType=80
    outb 0x06             ; bRequest=6 (Get_Descriptor)
    outb 0x00             ; Desc Index=0
    outb 0x01             ; Desc Type=1 (device)
    outb 0x00             ; Language ID=0
    outb 0x00             ;
    outb 0x40             ; wLength=64
    outb 0x00
    outb 0xdd             ; CRC16
    outb 0x94
    out4 0x03             ; EOP
    hiz
    bjmp rcvdt

get_config:               ; get config descriptor of (0,0)
    outb 0x80             ; SYNC
    outb 0xc3             ; PID=DATA0
    outb 0x80             ; bmRequestType=0
    outb 0x06             ; bRequest=6 (Get_Descriptor)
    outb 0x00             ; Desc Index=0
    outb 0x02             ; Desc Type=2 (configuration)
    outb 0x00             ; Language ID=0
    outb 0x00             ;
    outb 0x12             ; wLength=18
    outb 0x00
    outb 0xa4             ; CRC16
    outb 0xf4
    out4 0x03             ; EOP
    hiz
    bjmp rcvdt

set_address:              ; set address of device 0 to 1
    outb 0x80
    outb 0xc3
    outb 0x00
    outb 0x05
    outb 0x01
    outb 0x00
    outb 0x00
    outb 0x00
    outb 0x00
    outb 0x00
    outb 0xeb
    outb 0x25
    out4 0x03
    hiz
    bjmp rcvdt

set_config:               ; set active configuration of device 1 to 1 (default config)
    outb 0x80
    outb 0xc3
    outb 0x00
    outb 0x09
    outb 0x01
    outb 0x00
    outb 0x00
    outb 0x00
    outb 0x00
    outb 0x00
    outb 0x27
    outb 0x25
    out4 0x03
    hiz
    bjmp rcvdt

set_idle:
    outb 0x80             ; SYNC
    outb 0xc3             ; PID=DATA0
    outb 0x21             ; bmRequestType=21
    outb 0x0a             ; bRequest=a (Set_Idle)
    outb 0x00             ; wValue=0
    outb 0x00
    outb 0x00             ; wIndex=0
    outb 0x00
    outb 0x00             ; wLength=0
    outb 0x00
    outb 0xd6             ; CRC16
    outb 0x20
    out4 0x03             ; EOP
    hiz
    bjmp rcvdt

set_protocol:
    outb 0x80             ; SYNC
    outb 0xc3             ; PID=DATA0
    outb 0x21             ; bmRequestType=21
    outb 0x0b             ; bRequest=b (Set_Protocol)
    outb 0x00             ; wValue=0
    outb 0x00
    outr w                ; wIndex low byte
    outb 0x00
    outb 0x00             ; wLength=0
    outb 0x00
    outr protocol_crc_lo
    outr protocol_crc_hi
    out4 0x03             ; EOP
    hiz
    bjmp rcvdt

get_hid_report:
    outb 0x80             ; SYNC
    outb 0xc3             ; PID=DATA0
    outb 0x81             ; bmRequestType=81
    outb 0x06             ; bRequest=6 (Get_Descriptor)
    outb 0x00             ; Desc Index=0
    outb 0x22             ; Desc Type=22 HID
    outb 0x00             ; wInterfaceNumber=0
    outb 0x00
    outb 0x09             ; wLength=9
    outb 0x00
    outb 0xee             ; CRC16
    outb 0x0f
    out4 0x03             ; EOP
    hiz
    bjmp rcvdt

xinput_led:
    outb 0x80             ; SYNC
    outb 0xc3             ; PID=DATA0
    outb 0x01
    outb 0x03
    outb 0x02
    outb 0x5e             ; CRC16
    outb 0xce
    out4 0x03             ; EOP
    hiz
    bjmp rcvdt

xinput_magic:
    outb 0x80             ; SYNC
    outb 0xc3             ; PID=DATA0
    outb 0xc1             ; bmRequestType=c1
    outb 0x01             ; bRequest=1
    outb 0x00             ; wValue=0x0100
    outb 0x01
    outb 0x00             ; wIndex=0x0000
    outb 0x00
    outb 0x14             ; wLength=20
    outb 0x00
    outb 0x50             ; CRC16
    outb 0x68
    out4 0x03             ; EOP
    hiz
    bjmp rcvdt

rcvdt:
    ldi 64                ; receive up to 8 bytes of data from device by default
rcvdt2:
    in
rcvdt_eop:
    hiz
    be rcvdt_eop          ; wait for line idle
    hiz                   ; ensure delay before next transaction
    ret

; Receive an empty DATA packet with the same EOP handling as rcvdt2.
rcv_status:
    in_status
status_eop:
    hiz
    be status_eop
    hiz
    ret

setup_frame00:
    call frame
    outb 0x80             ; SYNC
    outb 0x2d             ; PID
    outb 0x00             ; ADDR:ENDP=0:0
    outb 0x10             ; + CRC5
    out4 0x03             ; EOP
    hiz
    ret

setup_frame10:
    call frame
    outb 0x80             ; SYNC
    outb 0x2d             ; PID
    outb 0x01             ; ADDR:ENDP=1:0
    outb 0xe8             ; + CRC5
    out4 0x03             ; EOP
    hiz
    ret

out1x:
	load 1
;    {16'h2dc8, 16'h301c},8BitDo Ultimate 2C
;    {16'h2dc8, 16'h310a}:
;      out_payload[0] = 8'h81;  // OUT endpoint 5 (81 0a)
;      out_payload[1] = 8'h0a;

	sub 0x2d
    bnz out1x_not8bitdo
	load 0
	sub 0xc8
	bnz out1x_not8bitdo
	load 3
	sub 0x30
	bnz out1x_not301c
	load 2
	sub 0x1c
	bnz out1x_not8bitdo

out1xis8bitdo:
    outb 0x80             ; SYNC
    outb 0xe1             ; PID=OUT
    outb 0x81             ; ADDR:ENDP
    outb 0x0a             ; + CRC5
    out4 0x03             ; EOP
    hiz
    ret

out1x_not301c:
	sub 1
	bnz out1x_not8bitdo
	load 2
	sub 0x0a
	bz	out1xis8bitdo

out1x_not8bitdo:
;    default: begin
;      out_payload[0] = 8'h01;  // OUT endpoint 2 (01 c1) - default
;      out_payload[1] = 8'hc1;

    outb 0x80             ; SYNC
    outb 0xe1             ; PID=OUT
    outb 0x01             ; ADDR:ENDP
    outb 0xc1             ; + CRC5
    out4 0x03             ; EOP
    hiz
    ret

in00:
    outb 0x80             ; SYNC
    outb 0x69             ; PID=IN
    outb 0x00             ; ADDR:ENDP=0:0
    outb 0x10             ; + CRC5
    out4 0x03             ; EOP
    hiz
    ret

in10:
    outb 0x80             ; SYNC
    outb 0x69             ; PID=IN
    outb 0x01             ; ADDR:ENDP=1:0
    outb 0xe8             ; + CRC5
    out4 0x03             ; EOP
    hiz
    ret

in1x:
	load 1
;    {16'h2dc8, 16'h301c},8BitDo Ultimate 2C
;    {16'h2dc8, 16'h310a}:
;      in_payload[0] = 8'h01;   // IN endpoint 4 (01 ba)
;      in_payload[1] = 8'hba;

	sub 0x2d
    bnz in1x_not8bitdo
	load 0
	sub 0xc8
	bnz in1x_not8bitdo
	load 3
	sub 0x30
	bnz in1x_not301c
	load 2
	sub 0x1c
	bnz in1x_not8bitdo

in1x_addr1_endp4:
    ldi 4
    bjmp in1x_selected

in1x_not301c:
	sub 1
	bnz in1x_not8bitdo
	load 2
	sub 0x0a
	bz	in1x_addr1_endp4

in1x_not8bitdo:
;    default: begin
;      in_payload[0] = arduino_keyboard ? 8'h01 : 8'h81;  // IN endpoint 4 or default 1
;      in_payload[1] = arduino_keyboard ? 8'hba : 8'h58;;

	load 5
	sub 5  ; type: keyboard | arduino

	bz in1x_addr1_endp4    ; Arduino keyboards and 8bitdo Ultimate 2C both use endpoint 4.

	; Check for TMK ADB keyboard / mouse converter vid: 0xfeed pid: 0x0adb
	load 1
	sub 0xfe
	bnz .nottmkadb
	load 0
	sub 0xed
	bnz	.nottmkadb
	load 3
	sub 0x0a
	bnz .nottmkadb
	load 2
	sub 0xdb
	bnz .nottmkadb

	load 5
	settype 6
	sub 1
	bz .in12	          ; If we did keyboard last time, fetch mouse event from endpont 2...

	settype 1
	bjmp .in11            ; ...otherwise fetch keyboard event from endpont 1.

.nottmkadb:
	; Check for Pi-top keyboard / trackpad, vid 1c40, pid 04d4
	load 1
	sub 0x1c
	bnz	.in11             ; Not a special device, fetch from endpoint 1.
	load 0
	sub 0x40
	bnz .in11
	load 3
	sub 0x04
	bnz .in11
	load 2
	sub 0xd4
	bnz .in11


	load 5
	settype 2
	bz .in12	          ; Currently presenting as unsupported consumer control device? Switch to mouse and get event from endpont 2

	settype 1
	sub 1
	bnz .in11             ; If previous event wasn't mouse or keyboard do keyboard next, fetch from endpont 1

	; Otherwise, currently presenting as keyboard, do consumer control device (mute/vol keys) and fetch from endpoint 3.
	settype 0 ; We don't know how to parse this but keyboard locks up if we don't fetch them - so ignore.
.in13:
    ldi 3
    bjmp in1x_selected

.in12:
    ldi 2
    bjmp in1x_selected

.in11:
    ldi 1
in1x_selected:
    outb 0x80             ; SYNC
    outb 0x69             ; PID=IN
    outr token_lo
    outr token_hi
    out4 0x03             ; EOP
    hiz
    ret

sendack:
    outb 0x80
    outb 0xd2
    out4 0x03
    hiz
    ret

; One 0.5 ms slot per port. Keep the peer's slot even if it is empty.
; The caller can already be two CALLs deep, so use tail branches.
frame:
    nextport
    wait
    bc sof2
    nextport
    wait
    bjmp sof

sof:
    be connerr
    bnf keep_alive
; Align SYNC so the four OUTBs end exactly at the aligned EOP label.
.sof_sync:
    outb 0x80
    outb 0xa5
    outb 0x00
    outb 0x10
keep_alive:
    out4 0x03             ; low-speed keep-alive
    hiz
    ret

sof2:
    bnf keep_alive2
.sof2_sync:
    outb 0x80
    outb 0xa5
    outb 0x00
    outb 0x10
keep_alive2:
    out4 0x03             ; low-speed keep-alive
    hiz
    nextport
    wait
    bjmp sof

control_in10:
    call frame
    call in10
    call rcvdt2
    bnak control_in10
    bstall control_in10_ready
    call sendack
control_in10_ready:
    ret

; Optional mouse status stage. NAK leaves W unchanged, so count attempts in W.
boot_mouse_status:
    call frame
    call in10
    call rcv_status
    bnak boot_mouse_retry
    bstall control_in10_ready
    call sendack
    ret
boot_mouse_retry:
    dec
    bnz boot_mouse_status
    ret

; GET_DESCRIPTOR(String, W). Return in time for the caller's CRC16.
string_request:
    outb 0x80             ; SYNC
    outb 0xc3             ; DATA0
    outb 0x80
    outb 0x06
    outr w                ; string index
    outb 0x03             ; STRING
    bz .language_list
    outb 0x09             ; LANGID 0x0409
    outb 0x04
    outb 0xff             ; wLength = 255
    outb 0x00
    ret

.language_list:
    outb 0x00             ; index 0 requires LANGID 0
    outb 0x00
    outb 0xff
    outb 0x00
    ret

; One attempt per stage. ACK the first packet, then send OUT DATA1.
; The next SETUP supersedes an incomplete or rejected string read.
string_reply:
    out4 0x03             ; EOP immediately after the caller's CRC16
    hiz
    call rcvdt
    bnak control_in10_ready
    bstall control_in10_ready
    call frame
    call in10
    ldi 0                 ; wait for EOP without writing the HID buffer
    call rcvdt2
    bnak control_in10_ready
    bstall control_in10_ready
    call sendack
    call frame
    bjmp status_out10

read_descriptor10:
    call frame
    call in10
    call rcvdt2
    bnak read_descriptor10
    bstall connerr
    call sendack
    bnz read_descriptor10
    ret

; Shared control-read status data packet, following an OUT token to endpoint 0.
; The caller checks the handshake flags for ACK, NAK retry, or STALL/timeout.
status_zlp:
    outb 0x80             ; SYNC
    outb 0x4b             ; PID=DATA1, zero-length payload
    outb 0x00             ; CRC16 of empty payload, low byte
    outb 0x00             ; CRC16 high byte
    out4 0x03             ; EOP
    hiz                   ; release bus for the device handshake
    bjmp rcvdt            ; receive handshake; tail jump preserves return stack

; set polling interval depending on typ_next, full_speed, x_input, VID, PID
getpollinterval:

;  casez ({nexttype[1:0], full_speed[port], x_input, vid, pid})
;    {2'bzz, 1'b0, 1'bz, 16'hzzzz, 16'hzzzz}: begin

	bnf	polllowspeed

    ; Poll the boot combo's two endpoints every two frames.
    load 5
    sub 4
    bz .polltwoframes

;    {2'b01, 1'b1, 1'b0, 16'hzzzz, 16'hzzzz}: begin
;      polling_interval <= 4'd1;   // 1ms for full-speed keyboard

	load 5
	sub 1
	bnz .pollnotkeyboard
	ldi 1
	ret
.pollnotkeyboard:
;    {2'b10, 1'b1, 1'b0, 16'hzzzz, 16'hzzzz}: begin
;      polling_interval <= 4'd2;   // 2ms for full-speed mouse
	sub 1
	bnz .pollnotmouse
.polltwoframes:
	ldi 2
	ret
.pollnotmouse:
;    {2'b11, 1'b1, 1'bz, 16'h2dc8, 16'hzzzz}: begin
;      polling_interval <= 4'd2;   // 2ms for 8BitDo
	sub 1 ; type == 3 (gamepad without xinput)?
	bz .pollcont8bitdogp
	sub 4 ; type == 7 (gamepad with xinput)?
	bnz .pollnot8bitdogp
.pollcont8bitdogp:
	load 1
	sub 0x2d
	bnz .pollnot8bitdogp
	load 0
	sub 0xc8
	bnz .pollnot8bitdogp
	ldi 2
	ret

.pollnot8bitdogp:
;    {2'b11, 1'b1, 1'b1, 16'hzzzz, 16'hzzzz}: begin
;      polling_interval <= 4'd4;   // 4ms for other Xbox-compatible controllers
	load 5
	sub 0x7
	bnz .polldefault
	ldi 4
	ret

.polldefault:
;      polling_interval <= 4'd8;   // 8ms by default
	ldi 8
	ret

polllowspeed:
;      polling_interval <= 4'd10;  // 10ms for low-speed devices
	ldi 0x10
	ret

; Return W=0 for devices whose existing poll path needs device-specific quirks.
legacy_composite:
    load 1
    sub 0xfe
    bz legacy_tmk
    sub 0x1e
    bnz .legacy_checked
    load 0
    sub 0x40
    bnz .legacy_checked
    load 2
    sub 0xd4
    bnz .legacy_checked
    load 3
    sub 0x04
    ret
legacy_tmk:
    load 0
    sub 0xed
    bnz .legacy_checked
    load 2
    sub 0xdb
    bnz .legacy_checked
    load 3
    sub 0x0a
.legacy_checked:
    ret

; SAVE 5 selects the decoder. SAVE 6 and 7 supply the low and high mask bytes.
configure_gamepad:
    load 5
    sub 7
    bz .map_xinput
    load 5
    sub 3
    bnz .map_done

    load 1
    sub 0x2d
    bnz .map_check_speedlink
    load 0
    sub 0xc8
    bnz .map_generic
    load 3
    sub 0x90
    bnz .map_8bitdo
    load 2
    sub 0x20
    bnz .map_8bitdo
    ldi 1
    save 5 0
    ldi 0x02
    save 6 0
    ldi 0x03
    save 7 0
    ret

.map_check_speedlink:
    load 1
    sub 0x07
    bnz .map_check_android
    load 0
    sub 0x38
    bnz .map_generic
    load 3
    sub 0x22
    bnz .map_generic
    load 2
    sub 0x17
    bnz .map_generic
    ldi 4
    bjmp .map_standard_mask

; Competition Pro Extra in Android mode (0079:181c). Pack buttons, X, Y.
.map_check_android:
    load 1
    bnz .map_check_thec64
    load 0
    sub 0x79
    bnz .map_generic
    load 3
    sub 0x18
    bnz .map_generic
    load 2
    sub 0x1c
    bnz .map_generic
    ldi 5
    save 5 0
    ldi 0x19
    bjmp .map_mask_low

; THEC64 Joystick (1c59:0023/0024). Keep the shared-ID adapter bytes too.
.map_check_thec64:
    sub 0x1c
    bnz .map_generic
    load 0
    sub 0x59
    bnz .map_generic
    load 3
    bnz .map_generic
    load 2
    sub 0x23
    bz .map_thec64
    sub 1
    bnz .map_generic
.map_thec64:
    ldi 6
    bjmp .map_standard_mask

.map_8bitdo:
    ldi 2
    bjmp .map_standard_mask
.map_generic:
    ldi 0
.map_standard_mask:
    save 5 0
    ldi 0xff
.map_mask_low:
    save 6 0
    ldi 0
    save 7 0
    ret

.map_xinput:
    ldi 3
    save 5 0
    ldi 0xbd
    save 6 0
    ldi 0x02
    save 7 0
.map_done:
    ret

; 8BitDo M30 2.4G in Switch mode uses the shared Pro Controller ID.
check_switch:
    load 1
    sub 0x05              ; VID 057e
    bnz setup_hid_report
    load 0
    sub 0x7e
    bnz setup_hid_report
    load 3
    sub 0x20              ; PID 2009
    bnz setup_hid_report
    load 2
    sub 0x09
    bnz setup_hid_report

; The M30 ignores wLength=9 and NAKs early OUT status. Skip the probe.
; A single NO_TIMEOUT command enables input after a cold start.
switch_init:
; Keep the report ID, three button bytes and the upper stick bits.
    ldi 7                 ; GAME_SWITCH_PRO
    save 5 0
    ldi 0xb9              ; bytes 0, 3, 4, 5, 7
    save 6 0
    ldi 1                 ; byte 8
    save 7 0

    call frame
    call out1x_not8bitdo  ; OUT to address 1, endpoint 2
    outb 0x80             ; SYNC
    outb 0xc3             ; DATA0
    outb 0x80             ; USB command report
    outb 0x04             ; NO_TIMEOUT
    outb 0x9e             ; CRC16
    outb 0x4c
    out4 0x03             ; EOP
    hiz
    call rcvdt            ; optional command, continue polling on failure
    bjmp init_finished

prgend:
