; Copyright (C) 2026 Elle Ball
; SPDX-License-Identifier: GPL-2.0-or-later
;
; editor.asm - the on-screen voice editor's program (docs/UI_EDITOR_PLAN.md),
; for the second HD6303 in rtl/board/dx7_editor.sv. Assemble with
; tools/build_editor.sh (Macro Assembler AS: asl + p2bin), which writes
; rtl/mem/editor.hex. The Edit page tables come from tools/gen_ed_edit.py.
;
; Voices shows the 32 internal voice names. The Edit page shows
; the voice in the edit buffer; Tab opens the synth's Function controls
; or returns to the previous view. Every frame, in vertical blank, the current
; page is redrawn from the DX7's RAM, so the screen follows whatever the
; panel or MIDI does. The page follows the firmware's mode: EDIT shows the
; Edit page, play mode Voices, and FUNCTION shows the Function page.
;
; The OSD assigns the keyboard (rows 0-1 say which).
; Then F1 flips the page, F2 swaps LFO and Pitch EG in Edit, F3
; swaps the operators' EGs and keyboard scaling, F4 their numbers and
; graphs (F6 and F7 change the graphs' time scale), and F6-F9
; toggle controller settings in Function. Voices F2 and F4 confirm
; Store and Recall. Edit F5 holds CHAR for voice name entry.
; Esc flips the reference card. Arrows move, Shift+1-6 toggle operators,
; - / = step by one, PgDn/PgUp by ten, Home/End move the data slider
; to maximum/minimum. The editor never writes the firmware's memory: it presses the
; DX7's own buttons (EDIT, OP SELECT, the parameter's edit button, NO/YES)
; one at a time, rereading the firmware's state before each press, until
; the firmware has the parameter under the cursor selected and the steps
; are done. The red cursor is always where the firmware is; a yellow one
; marks where the editor is still heading. In Voices the cursor keys
; move a yellow cursor and Enter loads that voice, so that browsing alone
; never throws away an edit.
;
; Screen: 40 x 26 cells; cell (row, col) at SCR + (row * 40 + col) * 2,
; character then attribute (fg << 4 | bg). Rows 0-1, cells 12-27 show the
; LCD (drawn by the video hardware); the rest is ours.

	cpu	6301			; the 6303 has the 6301 instruction set

; ------------------------------------------------------------- hardware
SCR	equ	$4000
STAT	equ	$5000			; R: b0 vblank, b1 firmware, b2 keys, b3 cartridge, b4 bank rejected
LEDL	equ	$5001			; LED segments, active low
LEDR	equ	$5002
KEYC	equ	$5003			; last PS/2 key code
PAD_A	equ	$91			; joypad codes (dx7_pad.sv)
PAD_X	equ	$92
KEYF	equ	$5004			; b0 E0 code, b1 pressed, b7 new
VIEWIO	equ	$5008			; b0 Name, b1 monitor, b2 piano
CARDIO	equ	$5005			; W: inhibit panel keys while reading
SLIDER	equ	$5007			; R/W: shared data entry slider
SWIO	equ	$5006			; W: b7 press / release, b5-0 switch
BMP	equ	$8000			; W: graphics, cell * 8 + pixel row

; the DX7's RAM (symbols from the v1.8 disassembly)
VOICES	equ	$1000			; 32 x 128 bytes, packed; name at +118
CART	equ	$6000			; the cartridge's, in the same form
EDBUF	equ	$2000			; M_PATCH_BUFFER_EDIT, 155 bytes
FWPEG	equ	$2160			; pitch EG as it is played: 4 rates, 4 levels
FWCURVE	equ	$2187			; level scaling, 43 bytes per operator, OP6 first
OPSTAT	equ	$209B			; operator on/off, bit 0 = OP6
PATCHNO	equ	$209D			; M_PATCH_NUMBER_CURRENT, 0-31
SELOP	equ	$209F			; selected operator, 0 = OP6
INMODE	equ	$20A1			; 0 play, 1 edit, 2 function
CURPAR	equ	$20A3			; edit parameter = edit button - 1
UISEL	equ	$20A4			; 5 = normal function controls
CURFUN	equ	$20A8			; function parameter = member button - 1
MONOPOL	equ	$20A9			; 0 poly, 1 mono
PORTMODE equ	$20AA			; poly: retain/follow, mono: fingered/full time
GLISS	equ	$20AB			; 0 off, 1 on
CRTINT	equ	$20AF			; M_PATCH_CURRENT_CRT_OR_INT, 0 = internal
BENDRNG	equ	$2328			; pitch bend range, in semitones
BENDSTEP equ	$2329			; 0 continuous, otherwise stepped
MIDICH	equ	$2573			; M_MIDI_RX_CH, 0-15
PORTIME	equ	$257D			; portamento time, 0-99
WHEELF	equ	$232E			; controller assignments: mod wheel, then
WHEELR	equ	$2336			; foot, breath, aftertouch; and ranges
; the firmware CPU's on-chip RAM $80-$FF, copied to $3000-$307F
FWRAM	equ	$3000-$80
FW_KBD	equ	FWRAM+$94		; E24/E25 left (0) / right ($FF)
FW_EG	equ	FWRAM+$95		; E21/E22 rate/level 1-4 (0-3)
FW_OSC	equ	FWRAM+$96		; E17 osc mode (0) / sync (1)

; panel switches (dx7_panel_kbd.sv numbering)
SW_STORE equ	32
SW_OPSEL equ	35
SW_EDIT	equ	36
SW_INT	equ	37
SW_CRT	equ	38
SW_FUNC	equ	39
SW_NO	equ	40
SW_YES	equ	41

PAGE_FUNC equ	2
UI_NAME	equ	3
UI_FUNC	equ	5

; ------------------------------------------------------- colours (MSX)
BLACK	equ	$1
DBLUE	equ	$4
LBLUE	equ	$5
CYAN	equ	$7
MRED	equ	$8
DYELLOW	equ	$A
LYELLOW	equ	$B
DGREEN	equ	$C
MAGENTA	equ	$D
GREY	equ	$E
WHITE	equ	$F

A_BAND	equ	$21			; membrane green on black
A_MARK	equ	$33			; loaded voice
A_SLOT	equ	$13			; cursor
A_TOP	equ	(GREY<<4)|BLACK		; rows 0-1 around the LCD
A_HEAD	equ	(WHITE<<4)|DBLUE	; page title
A_BAR	equ	(BLACK<<4)|CYAN		; title bar, right half
A_NAME	equ	(WHITE<<4)|DBLUE	; voice names, page background
A_HELP	equ	(DGREEN<<4)|GREY	; key help
A_KEY	equ	(DBLUE<<4)|GREY
A_NAV	equ	(BLACK<<4)|GREY
A_LBL	equ	(CYAN<<4)|DBLUE		; Edit page labels
A_VAL	equ	(WHITE<<4)|DBLUE	; Edit page values
A_CUR	equ	(WHITE<<4)|MRED		; parameter the firmware has selected
A_TGT	equ	(BLACK<<4)|LYELLOW	; where the editor is heading
A_OPON	equ	(BLACK<<4)|DYELLOW	; operator title, on
A_OPOFF	equ	(WHITE<<4)|LBLUE	; operator title, off

A_GRAPH	equ	(LYELLOW<<4)|BLACK	; operator graphs
A_ALG	equ	(DYELLOW<<4)|DBLUE	; algorithm diagram
A_ALGCUR equ	(MRED<<4)|DBLUE		; while the algorithm is being edited

; the graphs in the operator blocks
GCOLS	equ	14			; cells wide (6 pixels each), 4 high
GBASE	equ	30			; pixel row of level 0
GOP_PEG	equ	6			; gop: the pitch EG's graph, after OP6-OP1
OP_BP	equ	8			; offsets in an operator's parameters
OP_RS	equ	13

; work RAM
GBUF	equ	$0800			; pixels being drawn
GMAX	equ	GCOLS*8*4
GKEYS	equ	$0A00			; 7 x 43 bytes: what the graphs show

; graphics address of the graph below a block's title at (row, col)
gcell	function row,col,BMP+(((row)+1)*40+(col))*8
; cell address
pos	function row,col,SCR+((row)*40+(col))*2

; --------------------------------------------- variables (on-chip RAM)
	org	$0080
src	rmb	2			; copy source
dst	rmb	2			; next cell to write
lim	rmb	2			; fill end
eptr	rmb	2			; value table pointer
fptr	rmb	2			; field record pointer
v16	rmb	2			; number to print
pw	rmb	2			; power of ten
attr	rmb	1			; attribute for the current text
cnt	rmb	1
num	rmb	1			; voice number, BCD
vno	rmb	1			; voice index 0-47
cur	rmb	1			; current voice 0-31, $FF: not in this Voices
fwok	rmb	1			; STAT bit 1 this frame
shown	rmb	1			; opview << 7 | keys << 6 | page << 4 | fwok | pitchview
page	rmb	1			; 0 Voices, 1 Edit, 2 Function
voicepg	rmb	1			; most recent Voices or Edit view
prevmd	rmb	1			; INMODE last frame
prevpar	rmb	1			; last edit parameter, $FF outside edit mode
pitchview rmb	1			; block B: 0 LFO, 1 Pitch EG
opview	rmb	1			; operators: 0 EG, 1 keyboard scaling
nfld	rmb	1			; fields in this view
funcview rmb	1			; 0 general, 1 mod wheel, 2 foot, 3 breath, 4 aftertouch
arg	rmb	1			; value argument
tmp	rmb	2
dig	rmb	4			; decimal digits
dpos	rmb	1			; decimal point position
supz	rmb	1			; blank a leading zero
idx	rmb	1
hf	rmb	1			; help line: button flags
fwfld	rmb	1			; field the firmware has selected, $FF
target	rmb	1			; field under the cursor, $FF
edtarget rmb	1			; Edit field saved while another page is visible
want	rmb	1			; nonzero: still pressing towards target
pend	rmb	1			; value steps still to press (signed)
tries	rmb	1			; presses since the last key
injt	rmb	1			; frames left of the current tap
injsw	rmb	1			; switch being tapped
card	rmb	1			; reference card open
dircur	rmb	1			; Voices cursor 0-31, $FF: current voice
dirprev	rmb	1			; current voice last frame
dirvoice rmb	1			; voice being loaded
dirload	rmb	1			; 2: press MEMORY INT / CRT, 1: the voice, 0 idle
dirsw	rmb	1			; which of the two
dirview	rmb	1			; Voices of 0 internal, 1 cartridge voices
dirmax	rmb	1			; voices there: 32, or 0 without a cartridge
prevcrt	rmb	1			; CRTINT last frame
opkeys	rmb	1			; operator buttons to press, bit 0 = OP1
graph	rmb	1			; operators: 0 numbers, 1 graphs
tscale	rmb	1			; graph width: 0.5 s << tscale
shown2	rmb	1			; card << 7 | funcview << 4 | tscale << 1 | graph
gx	rmb	1			; pixel, relative to the buffer
gy	rmb	1
ghgt	rmb	1			; line length
gwid	rmb	1			; buffer: bytes per cell row
grows	rmb	1			; cell rows
gptr	rmb	2
gdst	rmb	2
gop	rmb	1			; graph looked at, 0 = OP6, 6 = pitch EG
gdone	rmb	1			; graphs drawn, bit 0 = OP6
algdone	rmb	1			; nonzero: the diagram is drawn
algno	rmb	1			; and shows this algorithm
algops	rmb	1			; with these operators on
algattr	rmb	1			; its colours, 0: not set yet
gprev	rmb	1
gnow	rmb	1
ghi	rmb	1			; level range in a column
glo	rmb	1
lev	rmb	3			; envelope level
spd	rmb	3			; its step
tgt	rmb	1
stage	rmb	1
egtgt	rmb	4			; targets of the stages
storebank rmb	1			; captured together with dirvoice
action	rmb	1			; 1 Store, 2 Recall, 3 name
stepno	rmb	1			; 0 awaiting confirmation
qread	rmb	1
qwrite	rmb	1
closing	rmb	1
notice	rmb	1
endpoint rmb	1			; 1 maximum, 2 minimum, 0 no request
finishval rmb	1			; slider position after retrigger
nameq	equ	$0C00			; 16 queued panel keys
keyflags rmb	1
egq	rmb	4			; rates of the stages, 0-63

; ---------------------------------------------------------------- code
	org	$A000
reset:
	lds	#$0FFF			; stack at the top of work RAM
	clr	dirmax
	ldaa	#$FF
	staa	shown
	staa	prevmd
	staa	prevpar
	staa	target
	staa	edtarget
	staa	fwfld
	clr	page
	clr	voicepg
	clr	pitchview
	clr	opview
	clr	graph
	clr	gop
	clr	algdone
	clr	algattr
	clr	gdone
	ldaa	#2			; 2 s
	staa	tscale
	clr	funcview
	clr	want
	clr	pend
	clr	endpoint
	clr	injt
	clr	card
	clr	dirload
	clr	opkeys
	clr	dirview
	clr	action
	clr	notice
	clr	stepno
	ldaa	#$FF
	staa	prevcrt
	staa	dircur
	staa	dirprev

frame:
	; wait for the start of vertical blank, reading keys meanwhile
fr_w1:	jsr	keypoll
	ldaa	STAT
	bita	#1
	bne	fr_w1
fr_w2:	jsr	keypoll
	ldaa	STAT
	bita	#1
	beq	fr_w2

	ldaa	STAT
	anda	#2
	staa	fwok
	beq	fr_lay
	jsr	follow
	jsr	follow_blockb
fr_lay:	ldaa	page			; firmware there or not, other page:
	asla
	asla
	asla
	asla
	oraa	fwok			; new layout
	oraa	pitchview
	staa	tmp
	ldaa	STAT			; the help depends on who has the keys
	anda	#4
	asla
	asla
	asla
	asla
	oraa	tmp
	tst	opview
	beq	fr_op
	oraa	#$80
fr_op:	ldab	funcview
	aslb
	aslb
	aslb
	orab	tscale
	aslb
	orab	graph
	tst	card
	beq	fr_cmp
	orab	#$80
fr_cmp:
	cmpa	shown
	bne	fr_new
	cmpb	shown2
	beq	fr_same
fr_new:	staa	shown
	stab	shown2
	jsr	layout
fr_same:
	jsr	leds
	jsr	kbdmode
	tst	fwok
	beq	frame
	tst	card
	bne	fr_inj
	tst	action
	bne	fr_params
	jsr	midi_ch
fr_params:
	jsr	findfw
	tst	page
	bne	fr_ed
	jsr	dir_names
	bra	fr_inj
fr_ed:	ldaa	page
	cmpa	#PAGE_FUNC
	beq	fr_fn
	jsr	edit_draw
	bra	fr_inj
fr_fn:	jsr	func_draw
fr_inj:	jsr	view
	jsr	message
	jsr	inject
	jmp	frame

; ------------------------------------------------- static page layout
view:
	ldaa	action
	cmpa	#3
	bne	v_card
	ldaa	#1
	bra	v_out
v_card:	tst	card
	beq	v_work
	ldaa	STAT
	anda	#4
	bra	v_out
v_work:	clra
	tst	page
	bne	v_out
	ldaa	#2
v_out:	staa	VIEWIO
	rts

layout:
	jsr	gforget
	ldaa	#BLACK
	staa	STAT			; border
	ldx	#pos(2,0)
	stx	lim
	ldx	#SCR
	ldd	#A_TOP			; char 0 (blank), attribute
	jsr	fill
	tst	card
	beq	lay_front
	jmp	reference
lay_front:
	ldx	#pos(23,0)		; page background
	tst	page
	bne	lay_bg
	ldx	#pos(19,0)
lay_bg:	stx	lim
	ldx	#pos(2,0)
	ldd	#A_NAME
	jsr	fill
	ldx	#pos(26,0)		; help rows
	stx	lim
	ldx	#pos(23,0)
	tst	page
	bne	lay_hl
	ldx	#pos(19,0)
lay_hl:	ldd	#A_HELP
	jsr	fill
	ldx	#t_common
	jsr	texts
	jsr	hints
	tst	fwok
	bne	lay_pg
	ldx	#t_nofw
	jmp	texts
lay_pg:	tst	page
	bne	lay_ed
	ldx	#t_dir
	jmp	texts
lay_ed:	ldaa	page
	cmpa	#PAGE_FUNC
	bne	lay_voice
	tst	funcview
	bne	lay_ctrl
	ldx	#t_func
	jmp	texts
lay_ctrl:
	ldx	#t_controller
	jsr	texts
	ldab	funcview
	aslb
	ldx	#titles-2
	abx
	ldx	0,x
	jmp	texts
lay_voice:
	ldx	#t_edhd
	jsr	texts
	ldx	#t_edit
	jsr	texts
	tst	graph
	bne	lay_gr
	ldx	#t_num
	jsr	texts
	ldx	#t_eg
	tst	opview
	beq	lay_ov
	ldx	#t_ks
lay_ov:	jsr	texts
lay_lfo:
	ldx	#t_lfo
	tst	pitchview
	beq	lay_b
	ldx	#t_pitch
	tst	graph
	beq	lay_b
	ldx	#t_pgraph
lay_b:
	jmp	texts

; gmore: Z set if X is past the last entry of gplace that is on the
; screen (the pitch EG's is, if block B shows it)
gmore:	cpx	#gplace+12
	bne	gm_end
	tst	pitchview
	rts
gm_end:	cpx	#gplace+14
	rts
lay_gr:	ldx	#gplace			; the graphs' own colours
lay_gb:	ldd	0,x			; graphics address -> cell address
	lsrd
	lsrd
	addd	#SCR-(BMP/4)
	inx
	inx
	pshx
	std	gptr
	ldab	#4
	stab	grows
lay_g1:	ldx	gptr
	ldaa	#GCOLS
	staa	cnt
lay_g2:	ldaa	#A_GRAPH
	staa	1,x
	inx
	inx
	dec	cnt
	bne	lay_g2
	ldd	gptr
	addd	#80
	std	gptr
	dec	grows
	bne	lay_g1
	pulx
	bsr	gmore
	bne	lay_gb
	tst	pitchview		; only envelopes have a time scale
	bne	lay_gt
	tst	opview
	bne	lay_lfo
lay_gt:	ldx	#t_duration
lay_width:
	jsr	texts
	ldx	#pos(7,31)
	stx	dst
	ldaa	#A_VAL
	staa	attr
	ldab	tscale
	ldaa	#6
	mul
	ldx	#s_times
	abx
	jsr	puts
	jmp	lay_lfo

; fill cells from X up to lim with D (A = character, B = attribute)
fill:
	std	0,x
	inx
	inx
	cpx	lim
	bne	fill
	rts

; draw a list of texts: fdb cell address, fcb attribute, characters, 0;
; the list ends with fdb 0
texts:
	ldd	0,x
	beq	tx_end
	std	dst
	ldaa	2,x
	staa	attr
	inx
	inx
	inx
tx_ch:	ldaa	0,x
	beq	tx_next
	inx
	stx	src
	ldab	attr
	ldx	dst
	std	0,x
	inx
	inx
	stx	dst
	ldx	src
	bra	tx_ch
tx_next:
	inx
	bra	texts
tx_end:	rts

; --------------------------------------------------------- text output
; putc: A = character at dst in attr, dst moves on
putc:
	ldab	attr
	ldx	dst
	std	0,x
	inx
	inx
	stx	dst
	rts

; puts: X = string ending in 0
puts:
	stx	src
ps_lp:	ldx	src
	ldaa	0,x
	beq	ps_end
	inx
	stx	src
	bsr	putc
	bra	ps_lp
ps_end:	rts

; putn: X = string, cnt = length
putn:
	stx	src
pn_lp:	ldx	src
	ldaa	0,x
	inx
	stx	src
	bsr	putc
	dec	cnt
	bne	pn_lp
	rts

; put2: A = 0-99 as two digits
put2:
	clr	tmp
p2_lp:	cmpa	#10
	bcs	p2_d
	suba	#10
	inc	tmp
	bra	p2_lp
p2_d:	psha
	ldaa	tmp
	adda	#'0'
	bsr	putc
	pula
	adda	#'0'
	bra	putc

; ---------------------------------------------------------------- keys
; Called while waiting for vertical blank: handles one waiting key event.
keypoll:
	ldaa	KEYF
	bmi	kp_ev
	rts
kp_ev:	staa	keyflags
	ldab	KEYC
	staa	KEYF			; taken
	bita	#2
	beq	kp_end
	tst	action
	beq	kp_normal
	jmp	modal_key
kp_end:	rts
kp_normal:
	cmpb	#$76			; Esc leaves confirmations to modal_key
	bne	kp_front
	ldaa	card
	eora	#1
	staa	card
	staa	CARDIO
	rts
kp_front:
	tst	card
	bne	kp_end
	bita	#1
	beq	kp_plain
	jmp	kp_ext
kp_plain:
	cmpb	#PAD_A
	bcs	kp_f1
	jmp	kp_pad
kp_f1:	cmpb	#$03			; F5 in Edit
	bne	kp_directory
	ldaa	page
	cmpa	#1
	bne	kp_ignore
	jmp	name_start
kp_directory:
	tst	page
	bne	kp_page
	cmpb	#$06
	beq	kp_store
	cmpb	#$0C
	bne	kp_page
	ldaa	#2
	jmp	confirm
kp_store:
	ldaa	dircur
	cmpa	dirmax
	bcc	kp_ignore
	staa	dirvoice
	ldaa	dirview
	staa	storebank
	ldaa	#1
	jmp	confirm
kp_ignore:
	rts
kp_page:
	cmpb	#$05			; F1: other page
	bne	kp_f2
	ldaa	voicepg
	eora	#1
	jmp	setpage
kp_f2:
	cmpb	#$06			; F2: LFO / Pitch EG (Edit)
	bne	kp_controllers
	ldaa	page
	cmpa	#1
	bne	kp_end
	ldaa	pitchview
	eora	#1
	staa	pitchview
	jsr	blockb
	stab	target
	jmp	mv_set
kp_controllers:
	cmpb	#$04			; F3: EG / keyboard scaling (Edit)
	bne	kp_ctrlkeys
	ldaa	page
	beq	kp_dirv
	cmpa	#1
	bne	kp_f3end
	ldaa	opview
	eora	#1
	staa	opview
	jsr	opfirst
	jmp	mv_set
kp_f3end:
	rts
kp_dirv:
	ldaa	dirview			; internal / cartridge (Voices)
	eora	#1
	staa	dirview
	ldaa	#$FF			; the cursor starts at the current voice
	staa	dircur
	rts
kp_ctrlkeys:
	ldaa	#1
	cmpb	#$0B			; F6 mod wheel
	beq	kp_ctrl
	inca
	cmpb	#$83			; F7 foot
	beq	kp_ctrl
	inca
	cmpb	#$01			; F9 breath
	beq	kp_ctrl
	inca
	cmpb	#$0A			; F8 aftertouch
	bne	kp_tab
kp_ctrl:
	pshb
	ldab	page
	cmpb	#PAGE_FUNC
	pulb
	beq	kp_controller
	jmp	kp_graph
kp_controller:
	cmpa	funcview
	bne	kp_view
	clra
kp_view:
	staa	funcview
	clr	target
	jmp	mv_set
kp_tab:	cmpb	#$0D			; Tab: open/close Function
	bne	kp_mn
	ldaa	page
	cmpa	#PAGE_FUNC
	beq	kp_back
	jsr	setfunc
	ldaa	INMODE
	cmpa	#PAGE_FUNC
	bne	kp_fn
	ldaa	UISEL
	cmpa	#UI_FUNC
	beq	kp_tabend
kp_fn:	ldaa	#1
	staa	want
kp_tabend:
	rts
kp_back:
	ldaa	voicepg
	jmp	setpage
kp_mn:	cmpb	#$5A			; Enter: load a voice (Voices)
	beq	kp_enter
	ldaa	page			; 1-6: operator on/off (Edit)
	cmpa	#1
	bne	kp_minus
	ldaa	keyflags
	bita	#4
	beq	kp_minus
	ldx	#opcodes
	ldaa	#1
kp_op:	cmpb	0,x
	beq	kp_ophit
	inx
	asla
	cmpa	#$40
	bne	kp_op
kp_minus:
	ldaa	#-1
	cmpb	#$4E			; -
	beq	kp_val
	ldaa	#1
	cmpb	#$55			; =
	beq	kp_val
	jmp	kp_graph
kp_ophit:
	eora	opkeys			; twice before it is pressed: no change
	staa	opkeys
	clr	tries
	rts
kp_enter:
	tst	page
	bne	kp_ret
	ldaa	dircur
	cmpa	dirmax
	bcc	kp_ret
	ldab	#SW_INT
	tst	dirview
	beq	kp_int
	incb				; SW_CRT
kp_int:	stab	dirsw
	staa	dirvoice
	ldaa	#2
	staa	dirload
kp_ret:	rts
opcodes:
	fcb	$16,$1E,$26,$25,$2E,$36	; PS/2 codes of 1-6
kp_val:	jmp	addval
kp_ext:	cmpb	#$5A			; keypad Enter
	beq	kp_enter
	clra				; cursor keys: 0-3 up down left right
	cmpb	#$75
	beq	kp_mv
	inca
	cmpb	#$72
	beq	kp_mv
	inca
	cmpb	#$6B
	beq	kp_mv
	inca
	cmpb	#$74
	beq	kp_mv
	tst	page
	bne	kp_steps
	tst	dirload
	bne	kp_ret
	clra
	cmpb	#$6C			; Home: first voice
	beq	kp_slot
	ldaa	#31
	cmpb	#$69			; End: last voice
	beq	kp_slot
	ldaa	#2			; PgDn/PgUp switch columns
	cmpb	#$7A
	beq	kp_mv
	cmpb	#$7D
	beq	kp_mv
	rts
kp_slot: staa	dircur
	rts
kp_steps:
	ldaa	#-10
	cmpb	#$7A
	beq	kp_val
	ldaa	#10
	cmpb	#$7D
	beq	kp_val
	ldaa	#1
	cmpb	#$6C
	beq	kp_limit
	inca
	cmpb	#$69
	bne	kp_ret
kp_limit:
	staa	endpoint
	clr	pend
	clr	tries
	staa	want
	rts
kp_padval: jmp	addval
kp_mv:	jmp	move
kp_graph:
	ldaa	page
	cmpa	#1
	bne	pd_end
	cmpb	#$0C			; F4: numbers / graphs
	bne	kg_t
	ldaa	graph
	eora	#1
	staa	graph
	rts
kg_t:	tst	graph
	beq	pd_end
	ldaa	tscale
	cmpb	#$0B			; F6: half the time
	bne	kg_y
	deca
	bmi	pd_end
	bra	kg_set
kg_y:	cmpb	#$83			; F7: twice the time
	bne	pd_end
	inca
	cmpa	#6
	beq	pd_end
kg_set:	staa	tscale
	rts
; joypad: A loads a voice in Voices and is +1 elsewhere; X shows
; the page's next view (Voices: internal, cartridge; Edit: EG, EG graphs, scaling, scaling graphs;
; Function: mod wheel, foot, aftertouch, breath, general)
kp_pad:	cmpb	#PAD_X
	bhi	pd_end
	beq	kp_padx
	ldaa	#1
	tst	page
	bne	kp_padval
	jmp	kp_enter
pd_end:	rts
kp_padx:
	ldaa	page
	cmpa	#PAGE_FUNC
	beq	kp_padf
	tsta
	bne	kp_padg
	jmp	kp_dirv
kp_padg:
	ldaa	graph			; numbers, graphs, the other numbers ...
	eora	#1
	staa	graph
	bne	pd_end
	ldab	#$04			; as F3
	jmp	kp_plain
kp_padf:
	ldab	funcview
	ldx	#padviews
	abx
	ldaa	0,x
	jmp	kp_view
padviews:
	fcb	1,2,4,0,3

; move: A = direction (0 up, 1 down, 2 left, 3 right)
move:
	tst	page
	bne	mv_page
	; Voices: up / down one voice, left / right one column, wrapping
	ldab	dircur
	cmpb	#32
	bcs	mv_dir
	clr	dircur			; cartridge voice playing: start at 1
	rts
mv_dir:	tst	dirload			; a load under way keeps its voice
	bne	mv_end
	ldx	#dirsteps
	psha
	tba
	pulb
	abx
	adda	0,x
	anda	#31
	staa	dircur
	rts
dirsteps:
	fcb	-1,1,16,16		; up, down, left, right
mv_page:
	staa	tmp
	ldab	target
	cmpb	#$FF
	bne	mv_nb
	clr	target			; no cursor yet: the first field
	bra	mv_set
mv_nb:	jsr	fldptr
	ldab	tmp
	abx
	ldaa	8,x
	staa	target
mv_set:	clr	pend
	clr	endpoint
	clr	tries
	ldaa	#1
	staa	want
mv_end:	rts

; addval: A = steps to add (signed)
addval:
	tst	page
	beq	av_end
	ldab	target
	cmpb	#$FF
	beq	av_end
	adda	pend
	cmpa	#99
	ble	av_lo
	ldaa	#99
av_lo:	cmpa	#-99
	bge	av_st
	ldaa	#-99
av_st:	staa	pend
	clr	tries
	ldaa	#1
	staa	want
av_end:	rts

; ------------------------------------------------------ firmware state
; Follow firmware mode changes. Tab and F1 can also change the view.
follow:
	ldaa	INMODE
	cmpa	prevmd
	beq	fo_end
	staa	prevmd
	tst	action
	bne	fo_end
	tst	dirload			; our own MEMORY press: keep the page
	bne	fo_end
	cmpa	#PAGE_FUNC
	bls	setpage
fo_end:	rts

; A panel selection of an LFO or Pitch EG button reveals its fields.
; While injecting, transient firmware selections leave the chosen view alone.
follow_blockb:
	ldaa	page
	cmpa	#1
	bne	fb_reset
	ldaa	INMODE
	cmpa	#1
	beq	fb_edit
fb_reset:
	ldaa	#$FF
	staa	prevpar
	rts
fb_edit:
	ldaa	CURPAR
	cmpa	prevpar
	beq	fb_end
	staa	prevpar
	cmpa	#28			; E29/E30, Pitch EG rate/level
	beq	fb_pitch
	cmpa	#29
	beq	fb_pitch
	cmpa	#20			; E21/E22, operator EG rate/level
	bcs	fb_lfo
	cmpa	#24			; E23-E25, break point, curve, depth
	bhi	fb_end
	tst	want
	bne	fb_end
	clrb
	cmpa	#22
	bcs	fb_op
	incb
fb_op:	cmpb	opview
	beq	fb_end
	stab	opview
	jmp	opfirst
fb_lfo:	cmpa	#8			; E9-E15, LFO
	bcs	fb_end
	cmpa	#14
	bhi	fb_end
	clrb
	bra	fb_target
fb_pitch:
	ldab	#1
fb_target:
	tst	want
	bne	fb_end
	cmpb	pitchview
	beq	fb_end
	stab	pitchview
	ldab	target
	stab	tmp
	jsr	blockb
	cmpb	tmp
	bhi	fb_end			; the cursor was not in block B
	stab	target
fb_end:	rts

setfunc:
	ldaa	#PAGE_FUNC
	clr	funcview
setpage:
	cmpa	page
	beq	fo_end
	ldab	page
	cmpb	#1
	bne	sp_save
	ldab	target
	stab	edtarget
sp_save:
	staa	page
	clr	funcview
	clr	want
	clr	pend
	clr	endpoint
	clr	tries
	clr	opkeys
	ldab	#$FF
	stab	dircur			; Voices opens at the current voice
	cmpa	#PAGE_FUNC
	beq	sp_func
	staa	voicepg
	cmpa	#1
	bne	sp_target
	ldab	edtarget
	bra	sp_target
sp_func:
	clrb				; first Function field
sp_target:
	stab	target
	rts

; fldptr: B = field index -> X = its record (12 bytes)
; fldtab: X = the field table of the Edit view shown; keeps A and B
fldtab:	pshb
	ldab	opview
	aslb
	orab	pitchview
	aslb
	ldx	#fldtabs
	abx
	ldx	0,x
	pulb
	rts

; blockb: B = the first field of block B in this view
blockb:	ldab	#BLOCKB_EG
	tst	opview
	beq	bb_end
	ldab	#BLOCKB_KS
bb_end:	rts

; opfirst: target = the selected operator's first EG or scaling field
opfirst:
	ldab	#5			; SELOP 0 = OP6, but OP1 comes first
	subb	SELOP
	bcc	of_op
	clrb
of_op:	ldaa	#EGSTEP
	tst	opview
	beq	of_mul
	ldaa	#KSSTEP
of_mul:	mul
	addb	#OPFIELDS
	stab	target
	rts

fldptr:
	ldaa	page
	cmpa	#PAGE_FUNC
	beq	fp_func
	jsr	fldtab
	bra	fp_offset
fp_func:
	ldx	#funfields
	tst	funcview
	beq	fp_offset
	ldx	#ctrlfields
fp_offset:
	stx	fptr
	ldaa	#12
	mul
	addd	fptr
	std	fptr
	ldx	fptr
	rts

; findfw: fwfld = the field the firmware has selected (matching mode,
; button, and operator or sub-parameter if applicable);
; without pending work the cursor follows it
findfw:
	ldaa	#$FF
	staa	fwfld
	ldaa	page
	beq	ff_none			; Voices has no fields
	cmpa	#PAGE_FUNC
	beq	ff_func
	ldaa	INMODE
	cmpa	#1
	beq	ff_edit
	jmp	ff_end
ff_none:
	rts
ff_edit:
	ldab	opview
	aslb
	orab	pitchview
	ldx	#nfields
	abx
	ldab	0,x
	stab	nfld
	jsr	fldtab
	clr	idx
ff_lp:	ldaa	3,x
	cmpa	CURPAR
	bne	ff_nx
	ldaa	4,x
	cmpa	#$FF
	beq	ff_sub
	cmpa	SELOP
	bne	ff_nx
ff_sub:	ldab	5,x
	beq	ff_hit
	pshx
	ldx	#FWRAM
	abx
	ldaa	0,x
	pulx
	cmpa	6,x
	bne	ff_nx
ff_hit:	ldaa	idx
	staa	fwfld
	bra	ff_end
ff_nx:	ldab	#12
	abx
	inc	idx
	ldaa	idx
	cmpa	nfld
	bne	ff_lp
	bra	ff_end
ff_func:
	ldaa	INMODE
	cmpa	#PAGE_FUNC
	bne	ff_end
	ldaa	UISEL
	cmpa	#UI_FUNC
	bne	ff_end
	ldx	#funfields
	tst	funcview
	beq	ff_func_start
	ldx	#ctrlfields
	jsr	ctrl_offset
	nega
	adda	CURFUN
	bra	ff_scan
ff_func_start:
	ldaa	CURFUN
ff_scan:
	clr	idx
ff_fl:	cmpa	3,x
	beq	ff_hit
	ldab	#12
	abx
	inc	idx
	ldab	idx
	tst	funcview
	beq	ff_six
	cmpb	#4
	bne	ff_fl
	bra	ff_end
ff_six:
	cmpb	#NFUNFIELD
	bne	ff_fl
ff_end:	tst	want
	bne	ff_ret
	ldaa	fwfld
	cmpa	#$FF
	beq	ff_ret
	staa	target
ff_ret:	rts

; inject: one step a frame. A tap holds a switch for 3 frames (8 for FUNCTION) and leaves
; it up for 3; between taps the firmware's state is read again and the
; next button chosen: EDIT until in edit mode, OP SELECT until the right
; operator, the parameter's button until it (and its sub-parameter) is
; selected, then YES / NO for the pending steps.
inject:
	ldaa	injt
	beq	ij_go
	deca
	staa	injt
	cmpa	#3
	bne	ij_end
	ldaa	injsw			; release
	cmpa	#$FE
	bne	ij_release
	ldaa	finishval
	staa	SLIDER
	rts
ij_release:
	tsta
	bmi	ij_end			; modifier held across taps
	staa	SWIO
ij_end:	rts
ij_go:	tst	action
	beq	ij_normal
	jmp	action_step
ij_normal:
	ldaa	dirload
	beq	ij_op
	; load a voice: the MEMORY buttons also leave Edit and Function
	dec	dirload
	ldab	dirsw
	cmpa	#2
	beq	ij_dir
	ldab	dirvoice
ij_dir:	tba
	jmp	press
ij_op:	ldaa	tries			; never press on forever
	cmpa	#60
	bcs	ij_opk
	clr	opkeys
	jmp	ij_done
ij_opk:	ldab	opkeys			; operator on/off: buttons 1-6 in Edit
	beq	ij_want
	ldaa	INMODE
	cmpa	#1
	beq	ij_opb
	ldaa	#SW_EDIT
	jmp	press
ij_opb:	clra				; lowest bit set = the button
	ldx	#opbits
ij_opl:	bitb	0,x
	bne	ij_oph
	inca
	inx
	bra	ij_opl
ij_oph:	eorb	0,x
	stab	opkeys
	jmp	press
opbits:	fcb	1,2,4,8,16,32,64
ij_want:
	tst	want
	beq	ij_end
	ldab	target
	cmpb	#$FF
	bne	ij_page
	jmp	ij_done
ij_page:	ldaa	page
	cmpa	#PAGE_FUNC
	beq	ij_func
	ldaa	INMODE
	cmpa	#1
	beq	ij_ed
	ldaa	#SW_EDIT
	bra	press
ij_ed:	jsr	fldptr
	ldaa	4,x			; operator
	cmpa	#$FF
	beq	ij_par
	cmpa	SELOP
	beq	ij_par
	ldaa	#SW_OPSEL
	bra	press
ij_par:	ldab	UISEL			; Name retains the previous CURPAR
	ldaa	3,x			; button
	cmpb	#UI_NAME
	beq	press			; reselect even the same parameter to leave Name
	cmpa	CURPAR
	bne	press
	ldab	5,x			; sub-parameter
	beq	ij_val
	pshx
	ldx	#FWRAM
	abx
	ldab	0,x
	pulx
	cmpb	6,x
	bne	press			; (A = button)
	bra	ij_val
ij_func:
	ldaa	INMODE
	cmpa	#PAGE_FUNC
	bne	ij_fnkey
	ldaa	UISEL
	cmpa	#UI_FUNC
	bne	ij_fnkey
	jsr	fldptr
	clra
	tst	funcview
	beq	ij_button
	jsr	ctrl_offset
ij_button:
	adda	3,x
	cmpa	CURFUN
	bne	press
	bra	ij_val
ij_fnkey:
	ldaa	#SW_FUNC
	bra	press
ij_val:	tst	endpoint
	bne	limit_value
	clr	tries			; pend itself limits these presses
	ldaa	pend
	beq	ij_done
	bmi	ij_no
	deca
	staa	pend
	ldaa	#SW_YES
	bra	press
ij_no:	inca
	staa	pend
	ldaa	#SW_NO
	bra	press
ij_done:
	clr	want
	rts
press:	staa	injsw
	oraa	#$80
	staa	SWIO
	cmpa	#SW_FUNC+$80		; let firmware finish entering Function before release
	bne	short_tap
	ldaa	#11
	bra	tap_time
short_tap:
	ldaa	#6
tap_time:
	staa	injt
	inc	tries
	rts

; Only move the slider after the firmware reaches the requested field.
; An unchanged ADC sample produces no event. If already near the end,
; move slightly inward for three frames before landing on the endpoint.
limit_value:
	ldaa	endpoint
	clr	endpoint
	deca
	nega
	coma				; FF or 00
	staa	finishval
	eora	SLIDER
	cmpa	#12
	ldaa	finishval
	bcc	lv_direct
	eora	#12
	ldab	#6
	bra	lv_write
lv_direct:
	ldab	#3
lv_write:
	stab	injt
	ldab	#$FE
	stab	injsw
	staa	SLIDER
	rts

; Voices confirmations capture the slot before MEMORY can move the cursor.
confirm:
	tst	dirload
	bne	ac_ret
	staa	action
	clr	stepno
ac_ret:	rts

name_start:
	clr	qread
	clr	qwrite
	clr	closing
	ldaa	#3
	staa	action
	ldaa	#1
	staa	VIEWIO
	staa	stepno
	clr	want
	clr	pend
	clr	endpoint
	clr	opkeys
	rts

modal_key:
	tst	stepno
	bne	mk_name
	cmpb	#$5A			; Enter
	bne	mk_cancel
	inc	stepno
	rts
mk_cancel:
	cmpb	#$76			; Esc
	bne	ac_ret
	clr	action
	rts
mk_name:
	psha
	ldaa	action
	cmpa	#3
	pula
	bne	ac_ret
	tst	closing
	bne	ac_ret
	bita	#1
	beq	mk_plain
	ldaa	#SW_NO
	cmpb	#$6B
	beq	mk_push
	inca
	cmpb	#$74
	beq	mk_push
	cmpb	#$5A
	bne	ac_ret
mk_close:
	inc	closing
	rts
mk_plain:
	cmpb	#$5A
	beq	mk_close
	cmpb	#$76
	beq	mk_close
	ldx	#char_keys
	clra
mk_scan:
	cmpb	0,x
	beq	mk_push
	inx
	inca
	cmpa	#40
	bne	mk_scan
	rts
mk_push:
	ldab	qwrite
	incb
	andb	#15
	cmpb	qread
	beq	ac_ret
	ldx	#nameq
	pshb
	ldab	qwrite
	abx
	staa	0,x
	pulb
	stab	qwrite
	rts
; Yamaha v1.8 TABLE_ASCII_CHARS, indexed by switch number. EDIT is held.
char_keys:
	fcb	$16,$1E,$26,$25,$2E,$36,$3D,$3E,$46,$45	; 1-0
	fcb	$1C,$32,$21,$23,$24,$2B,$34,$33,$43,$3B	; A-J
	fcb	$42,$4B,$3A,$31,$44,$4D,$15,$2D,$1B,$2C	; K-T
	fcb	$3C,$2A,$1D,$22,$35,$1A,$FF,$4E,$49,$29	; U-Z, -, ., space

; Run only between completed taps. A chord holds its modifier across taps.
action_step:
	ldab	stepno
	beq	as_wait
	ldaa	action
	cmpa	#3
	bne	as_dir
	jmp	as_name
as_dir:	cmpa	#2
	beq	as_recall
	inc	stepno
	cmpb	#1
	bne	as_store
	ldaa	#SW_INT
	adda	storebank
	jmp	press
as_store:
	cmpb	#2
	bne	as_slot
	ldaa	INMODE
	bne	as_done
	ldaa	UISEL
	cmpa	storebank
	bne	as_done
	ldaa	#SW_STORE+$80
	bra	as_hold
as_slot:
	cmpb	#3
	bne	as_release
	ldaa	UISEL
	cmpa	storebank
	bne	as_release
	tst	FWRAM+$93		; STORE accepted
	beq	as_release
	ldaa	dirvoice
	jmp	press
as_release:
	ldaa	#SW_STORE
	staa	SWIO
as_done:
	clr	action
as_wait:
	rts
as_hold:
	staa	SWIO
	ldaa	#6
	staa	injt
	ldaa	#$FF			; skip automatic release
	staa	injsw
	rts
as_recall:
	inc	stepno
	cmpb	#1
	bne	ar_fn
	ldaa	#SW_FUNC
	jmp	press
ar_fn:	cmpb	#2
	bne	ar_yes
	ldaa	#8			; Function 9
	jmp	press
ar_yes:	cmpb	#5
	beq	ar_end
	ldaa	INMODE
	cmpa	#2
	bne	as_done
	ldaa	CURFUN
	cmpa	#8
	bne	as_done
	ldaa	#SW_YES
	jmp	press
ar_end:	clr	action
	ldaa	#1
	jmp	setpage

as_name:
	cmpb	#1
	bne	an_select
	inc	stepno
	ldaa	INMODE
	cmpa	#1
	bne	an_edit
	jmp	action_step
an_edit:
	ldaa	#SW_EDIT
	jmp	press
an_select:
	cmpb	#2
	bne	an_hold
	inc	stepno
	ldaa	#31			; Edit 32
	jmp	press
an_hold:
	cmpb	#3
	bne	an_type
	ldaa	UISEL
	cmpa	#UI_NAME
	bne	as_done
	inc	stepno
	ldaa	#SW_EDIT+$80
	bra	as_hold
an_type:
	ldaa	STAT
	bita	#4
	beq	an_end
	tst	FWRAM+$99		; CHAR mode must still be active
	beq	an_end
	ldab	qread
	cmpb	qwrite
	bne	an_pop
	tst	closing
	bne	an_end
	rts
an_end:	clr	VIEWIO
	ldaa	#SW_EDIT
	staa	SWIO
	clr	action
	; Releasing CHAR leaves Yamaha's Name parameter and blink active.
	; Allow the panel to scan the release before selecting a normal field.
	ldaa	#3
	staa	injt
	ldaa	STAT
	bita	#4
	beq	an_done			; keyboard handed to the expert Panel
	ldab	target
	cmpb	#$FF
	bne	an_restore
	clr	target			; first Edit field (Algorithm)
an_restore:
	jmp	mv_set
an_done:
	rts
an_pop:	ldx	#nameq
	abx
	incb
	andb	#15
	stab	qread
	ldaa	0,x
	jmp	press

; Use the top banner for confirmations and feedback, the footer for Name.
message:
	ldaa	STAT
	bita	#4
	bne	msg_mode
	tst	stepno
	bne	msg_mode
	clr	action			; cancel unanswered prompts in Panel
msg_mode:
	ldaa	action			; keep confirmations visible during a warning
	bne	msg_show
	ldaa	STAT
	anda	#16
	bne	msg_show
	tst	card
	bne	msg_show
	tst	page
	bne	msg_show
	ldab	$20A5
	cmpb	#1
	bne	msg_load
	ldaa	#32
	bra	msg_show
msg_load:
	tst	dirview
	bne	msg_show
	tst	PATCHNO
	bne	msg_show
	ldaa	STAT
	anda	#64
msg_show:
	tsta
	beq	msg_state
	; Once Enter is accepted, Esc can no longer cancel the operation.
	tst	stepno
	beq	msg_state
	cmpa	#3
	bcc	msg_state
	oraa	#$80
msg_state:
	cmpa	notice
	beq	msg_end
	staa	notice
	ldab	#$FF
	stab	shown			; restore normal hints next frame
msg_end:	tsta
	beq	msg_ret
	ldx	#t_storing
	cmpa	#$81
	beq	msg_draw
	ldx	#t_recalling
	cmpa	#$82
	beq	msg_draw
	ldx	#t_loaded
	cmpa	#64
	beq	msg_draw
	ldx	#t_dirty
	cmpa	#32
	beq	msg_draw
	ldx	#t_reject
	cmpa	#16
	beq	msg_draw
	ldx	#t_name
	cmpa	#3
	beq	msg_draw
	ldx	#t_recall
	cmpa	#2
	beq	msg_draw
	ldx	#t_store
msg_draw:
	jmp	texts
msg_ret:rts

t_storing:
	fdb	pos(2,0)
	fcb	A_TGT
	fcc	" Storing voice...                       "
	fcb	0
	fdb	0

t_recalling:
	fdb	pos(2,0)
	fcb	A_TGT
	fcc	" Recalling edits...                     "
	fcb	0
	fdb	0

t_store:
	fdb	pos(2,0)
	fcb	A_TGT
	fcc	" Overwrite slot? Enter yes / Esc cancel "
	fcb	0
	fdb	0
t_recall:
	fdb	pos(2,0)
	fcb	A_TGT
	fcc	" Recall edits? Enter yes / Esc cancel   "
	fcb	0
	fdb	0
t_name:
	fdb	pos(25,0)
	fcb	A_TGT
	fcc	"A-Z 0-9 Space - .  L/R   Enter/Esc end  "
	fcb	0
	fdb	0
t_loaded:
	fdb	pos(2,0)
	fcb	$31
	fcc	" Bank loaded / 01          "
	fcb	0
	fdb	0
t_dirty:
	fdb	pos(2,0)
	fcb	$31
	fcc	" Voices / Load loses edits "
	fcb	0
	fdb	0
t_reject:
	fdb	pos(2,0)
	fcb	A_CUR
	fcc	" Bank rejected             "
	fcb	0
	fdb	0

; -------------------------------------------------------- Function page
FUNC_COL equ	23			; room for the 16-character portamento label

func_draw:
	tst	funcview
	bne	ctrl_draw
	ldaa	#A_VAL
	staa	attr
	ldx	#pos(5,FUNC_COL)
	stx	dst
	ldx	#s_poly
	tst	MONOPOL
	beq	fu_mode
	ldx	#s_mono
fu_mode:
	jsr	puts
	ldx	#pos(7,FUNC_COL)
	stx	dst
	ldaa	BENDRNG
	tst	BENDSTEP
	beq	fu_range
	ldaa	#12			; firmware uses the full range for stepped bend
fu_range:
	jsr	put2
	ldx	#pos(9,FUNC_COL)
	stx	dst
	ldaa	BENDSTEP
	jsr	put2
	ldx	#pos(11,FUNC_COL)
	stx	dst
	ldab	MONOPOL
	aslb
	addb	PORTMODE
	aslb
	ldx	#porta_names
	abx
	ldx	0,x
	ldaa	#16
	staa	cnt
	jsr	putn
	ldx	#pos(13,FUNC_COL)
	stx	dst
	ldaa	GLISS
	jsr	put_onoff
	ldx	#pos(15,FUNC_COL)
	stx	dst
	ldaa	PORTIME
	jsr	put2
	jmp	ev_cur

; Four consecutive Function buttons per controller, starting at button 17.
ctrl_offset:
	ldaa	funcview
	deca
	asla
	asla
	rts

ctrl_draw:
	ldaa	#A_VAL
	staa	attr
	ldx	#pos(7,FUNC_COL)
	stx	dst
	ldab	funcview
	aslb
	ldx	#WHEELF-2
	abx
	ldaa	0,x
	staa	tmp+1
	ldaa	WHEELR-WHEELF,x
	jsr	put2
	ldx	#pos(9,FUNC_COL)
	stx	dst
	ldaa	tmp+1
	anda	#1
	jsr	put_onoff
	ldx	#pos(11,FUNC_COL)
	stx	dst
	ldaa	tmp+1
	anda	#2
	jsr	put_onoff
	ldx	#pos(13,FUNC_COL)
	stx	dst
	ldaa	tmp+1
	anda	#4
	jsr	put_onoff
	jmp	ev_cur

; Same record layout as fld_tab; the unused operator/sub-parameter slots
; are skipped by Function selection.
NFUNFIELD equ	6
funfields:
	fdb	pos(5,FUNC_COL)
	fcb	4,1,$FF,0,0,0,0,1,0,0	; F2 Poly/Mono
	fdb	pos(7,FUNC_COL)
	fcb	2,2,$FF,0,0,0,0,2,1,1	; F3 pitch bend range
	fdb	pos(9,FUNC_COL)
	fcb	2,3,$FF,0,0,0,1,3,2,2	; F4 pitch bend step
	fdb	pos(11,FUNC_COL)
	fcb	16,4,$FF,0,0,0,2,4,3,3	; F5 portamento mode
	fdb	pos(13,FUNC_COL)
	fcb	3,5,$FF,0,0,0,3,5,4,4	; F6 glissando
	fdb	pos(15,FUNC_COL)
	fcb	2,6,$FF,0,0,0,4,5,5,5	; F7 portamento time

ctrlfields:
	fdb	pos(7,FUNC_COL)
	fcb	2,16,$FF,0,0,0,0,1,0,0	; Mod wheel range, Function button 17
	fdb	pos(9,FUNC_COL)
	fcb	3,17,$FF,0,0,0,1,2,1,1	; its pitch, button 18
	fdb	pos(11,FUNC_COL)
	fcb	3,18,$FF,0,0,0,2,3,2,2	; its amplitude, button 19
	fdb	pos(13,FUNC_COL)
	fcb	3,19,$FF,0,0,0,3,4,3,3	; its EG bias, button 20

; ------------------------------------------------------------ Edit page
edit_draw:
	jsr	algdraw
	jsr	algcolor
	ldx	#ev_edit
	bsr	edit_values
	tst	graph
	beq	ev_num1
	jsr	opgraph
	jsr	readouts
	ldx	#ev_graph
	bra	ev_ops
ev_num1:
	ldx	#ev_num
	bsr	edit_values
	ldx	#ev_eg
	tst	opview
	beq	ev_ops
	ldx	#ev_ks
ev_ops:	bsr	edit_values
	ldx	#ev_lfo
	tst	pitchview
	beq	ev_block
	tst	graph			; its graph has a readout instead
	bne	ev_cur
	ldx	#ev_pitch
ev_block:
	bsr	edit_values
	bra	ev_cur
edit_values:
ev_lp:	ldd	0,x
	bne	ev_go
	rts
ev_go:	std	dst
	ldaa	3,x
	staa	arg
	ldab	2,x
	stx	eptr
	ldaa	#A_VAL
	staa	attr
	aslb
	ldx	#fmt_tab
	abx
	ldx	0,x
	jsr	0,x
	ldx	eptr
	inx
	inx
	inx
	inx
	bra	ev_lp
	; cursors: the firmware's, then where the editor is heading
ev_cur:	ldab	fwfld
	cmpb	#$FF
	beq	ev_tgt
	ldaa	#A_CUR
	bsr	hilite
ev_tgt:	tst	want
	beq	ev_hlp
	ldab	target
	cmpb	fwfld
	beq	ev_hlp
	cmpb	#$FF
	beq	ev_hlp
	ldaa	#A_TGT
	bsr	hilite
ev_hlp:	ldaa	page
	cmpa	#PAGE_FUNC
	beq	ev_end
	jmp	help
ev_end:	rts

; hilite: A = attribute for field B's cells
hilite:
	staa	attr
	pshb
	jsr	fldptr
	pulb
	ldaa	2,x
	staa	cnt
	tst	graph
	beq	hi_at
	ldaa	page
	cmpa	#1
	bne	hi_at
	bsr	lfofld			; the LFO stays where it is
	bcc	hi_at
	jsr	gfield
hi_at:	ldx	0,x
hi_lp:	ldaa	attr
	staa	1,x
	inx
	inx
	dec	cnt
	bne	hi_lp
	rts

; lfofld: carry clear if field B belongs to the LFO; B is kept
lfofld:	tst	pitchview
	bne	lf_no
	ldaa	#BLOCKB_EG
	tst	opview
	beq	lf_v
	ldaa	#BLOCKB_KS
lf_v:	psha
	tsx
	cmpb	0,x
	pula				; (no flags)
	rts
lf_no:	sec
	rts

; value formats (gen_ed_edit.py F_*): arg = edit buffer offset, or the
; operator for f_opon
fmt_tab:
	fdb	f_d2, f_d1, f_det, f_note, f_onoff, f_wave, f_freq, f_name
	fdb	f_opon, f_alg, f_mode, f_bp, f_curve

getv:	ldx	#EDBUF
	ldab	arg
	abx
	ldaa	0,x
	rts

f_d2:	jsr	getv
	jmp	put2

f_d1:	jsr	getv
	adda	#'0'
	jmp	putc

f_alg:	jsr	getv
	inca
	jmp	put2

f_det:	jsr	getv			; 0-14 = -7..+7
	suba	#7
	bne	fd_sg
	ldaa	#' '
	jsr	putc
	ldaa	#'0'
	jmp	putc
fd_sg:	bpl	fd_p
	nega
	psha
	ldaa	#'-'
	bra	fd_o
fd_p:	psha
	ldaa	#'+'
fd_o:	jsr	putc
	pula
	adda	#'0'
	jmp	putc

f_note:	jsr	getv			; 0-48 = C1-C5
	clrb
fn_lp:	cmpa	#12
	bcs	fn_d
	suba	#12
	incb
	bra	fn_lp
fn_d:	stab	tmp
	asla
	tab
	ldx	#notenm
	abx
	ldaa	#2
	staa	cnt
	jsr	putn
	ldaa	tmp
	adda	#'1'
	jmp	putc

; break point 0-99 = A-1 to C8: note, sharp if any, octave; 4 cells
f_bp:	jsr	getv
	adda	#9			; semitones above C-1
	clrb
fb2_lp:	cmpa	#12
	bcs	fb2_d
	suba	#12
	incb
	bra	fb2_lp
fb2_d:	stab	tmp
	asla
	tab
	ldx	#notenm
	abx
	stx	src
	ldaa	0,x
	jsr	putc
	clr	cnt			; cells still blank at the end
	ldx	src			; (putc changes X)
	ldaa	1,x
	cmpa	#' '
	beq	fb2_o
	jsr	putc
	inc	cnt
fb2_o:	ldaa	tmp
	bne	fb2_p
	ldaa	#'-'			; octave -1
	jsr	putc
	inc	cnt
	ldaa	#2
fb2_p:	adda	#'0'-1
	jsr	putc
fb2_sp:	ldaa	cnt
	cmpa	#2
	bcc	fb2_e
	ldaa	#' '
	jsr	putc
	inc	cnt
	bra	fb2_sp
fb2_e:	rts

f_curve:
	jsr	getv
	anda	#3
	asla
	asla
	tab
	ldx	#curvenm
	abx
	ldaa	#4
	staa	cnt
	jmp	putn

f_onoff:
	jsr	getv
put_onoff:
	ldx	#s_on
	tsta
	bne	put3
	ldx	#s_off
put3:
	ldaa	#3
	staa	cnt
	jmp	putn

f_mode:	jsr	getv
	ldx	#s_fix
	tsta
	bne	put3
	ldx	#s_rat
	bra	put3

f_wave:	jsr	getv
	cmpa	#5
	bls	fw_ok
	ldaa	#6			; out of range: blank
fw_ok:	ldab	#6
	mul
	ldx	#wavenm
	abx
	ldaa	#6
	staa	cnt
	jmp	putn

f_name:	ldaa	#10
	staa	cnt
	jsr	getv			; X -> first character
	stx	src
fm_lp:	ldx	src
	ldaa	0,x
	inx
	stx	src
	cmpa	#$20			; only printable ASCII
	bcs	fm_sp
	cmpa	#$7F
	bcs	fm_put
fm_sp:	ldaa	#' '
fm_put:	ldab	#A_VAL
	stab	attr
	ldab	action
	cmpb	#3
	bne	fm_out
	dex
	cpx	FWRAM+$F9
	bne	fm_out
	ldab	#A_TGT
	stab	attr
fm_out:	jsr	putc
	dec	cnt
	bne	fm_lp
	rts

; operator title "OPn", coloured by its on/off bit
f_opon:	ldaa	OPSTAT
	ldab	arg
	beq	fo_bit
fo_sh:	lsra
	decb
	bne	fo_sh
fo_bit:	ldab	#A_OPOFF
	lsra
	bcc	fo_at
	ldab	#A_OPON
fo_at:	stab	attr
	ldaa	#'O'
	jsr	putc
	ldaa	#'P'
	jsr	putc
	ldaa	#'6'
	suba	arg
	jmp	putc

; frequency, 5 cells; arg = the operator's mode byte (coarse, fine after)
;   ratio: coarse 0 = 0.50, else coarse; times 1 + fine / 100: " 0.50" to
;          "61.69"
;   fixed: 10 ** (coarse & 3) * 10 ** (fine / 100) Hz: "1.000" to "9772."
f_freq:	jsr	getv
	ldab	2,x			; fine
	cmpb	#99
	bls	fq_f
	ldab	#99
fq_f:	stab	tmp
	ldaa	1,x			; coarse
	staa	tmp+1
	tst	0,x
	bne	fq_fix
	addb	#100
	tsta
	bne	fq_mul
	lsrb				; coarse 0: (100 + fine) / 2
	clra
	bra	fq_rat
fq_mul:	mul				; coarse * (100 + fine)
fq_rat:	std	v16
	ldaa	#2
	staa	dpos
	staa	supz
	bra	fq_out
fq_fix:	aslb
	ldx	#fixtab
	abx
	ldd	0,x
	std	v16
	ldaa	tmp+1
	anda	#3
	inca
	staa	dpos
	clr	supz
fq_out:	jsr	dec4
	clr	idx
fq_lp:	ldaa	idx
	cmpa	dpos
	bne	fq_c
	ldaa	#'.'
	jsr	putc
fq_c:	ldaa	idx
	cmpa	#4
	beq	fq_end
	ldx	#dig
	ldab	idx
	abx
	ldaa	0,x
	tst	idx
	bne	fq_p
	tst	supz
	beq	fq_p
	cmpa	#'0'
	bne	fq_p
	ldaa	#' '
fq_p:	jsr	putc
	inc	idx
	bra	fq_lp
fq_end:	rts

; dec4: v16 (0-9999) -> dig[0-3], ASCII
dec4:	ldx	#dig
	ldd	#1000
	bsr	dgt
	ldd	#100
	bsr	dgt
	ldd	#10
	bsr	dgt
	ldaa	v16+1
	adda	#'0'
	staa	0,x
	rts
dgt:	std	pw
	ldaa	#'0'
	staa	0,x
	ldd	v16
dg_lp:	subd	pw
	bcs	dg_e
	inc	0,x
	bra	dg_lp
dg_e:	addd	pw
	std	v16
	inx
	rts

; ------------------------------------------------------------- graphics
; Pixels are drawn into a buffer in work RAM and then copied to the
; graphics memory in one go. The buffer holds gwid / 8 cells per row, 8
; bytes per cell, bit 5 = left column.

; gopen: clear the buffer; A = bytes per cell row, B = cell rows
gopen:
	staa	gwid
	stab	grows
	ldx	#GBUF
	ldd	#0
go_lp:	std	0,x
	inx
	inx
	cpx	#GBUF+GMAX
	bne	go_lp
	rts

; plot: set the pixel at gx, gy; vline: ghgt pixels from there down (at
; least one), gy moves on
vline:
	bsr	plot
	inc	gy
	dec	ghgt
	bne	vline
	rts
plot:
	ldaa	gy
	lsra
	lsra
	lsra
	ldab	gwid
	mul
	addd	#GBUF
	std	gptr
	ldab	gx
	aslb
	ldx	#pixtab
	abx
	ldaa	1,x			; bit
	ldab	0,x			; cell * 8
	ldx	gptr
	abx
	ldab	gy
	andb	#7
	abx
	oraa	0,x
	staa	0,x
	rts

; gshow: copy the buffer to the cells at gdst
gshow:
	ldx	#GBUF
	stx	gptr
gs_row:	ldab	gwid
	stab	cnt
	ldd	gdst
	pshb
	psha
gs_lp:	ldx	gptr
	ldd	0,x
	inx
	inx
	stx	gptr
	ldx	gdst
	std	0,x
	inx
	inx
	stx	gdst
	dec	cnt
	dec	cnt
	bne	gs_lp
	pula
	pulb
	addd	#320
	std	gdst
	dec	grows
	bne	gs_row
	rts

; gforget: clear the graphics memory; everything is to be drawn again and
; the diagram coloured again
gforget:
	ldx	#BMP
	ldd	#0
gf_lp:	std	0,x
	inx
	inx
	cpx	#BMP+$2000
	bne	gf_lp
	staa	algdone
	staa	algattr
	staa	gdone
	rts

; ---------------------------------------------------- algorithm diagram
; Boxes for the operators that are on, bare digits for those that are off
algdraw:
	ldaa	EDBUF+134
	anda	#31
	ldab	OPSTAT
	andb	#$3F
	tst	algdone
	beq	ad_go
	cmpa	algno
	bne	ad_go
	cmpb	algops
	bne	ad_go
	rts
ad_go:	staa	algno
	stab	algops
	inc	algdone
	ldd	#((ALGCOLS*8)<<8)|ALGROWS
	jsr	gopen
	ldab	algno
	aslb
	ldx	#algtab
	abx
	ldx	0,x
	stx	eptr
	ldaa	#1
	staa	idx
ad_op:	ldx	eptr
	ldd	0,x
	std	gx
	inx
	inx
	stx	eptr
	ldaa	#1			; OPSTAT bit 5 = OP1
	ldab	#6
	subb	idx
	beq	ad_bit
ad_sh:	asla
	decb
	bne	ad_sh
ad_bit:	clrb
	bita	algops
	beq	ad_off
	comb
ad_off:	stab	tmp			; $FF: reversed
	ldab	idx
	decb
	ldaa	#7
	mul
	ldx	#digits
	abx
	stx	fptr
	ldaa	#7
	staa	hf
ad_row:	ldx	fptr
	ldaa	0,x
	inx
	stx	fptr
	eora	tmp
	asla				; 7 columns from the top
	staa	num
	ldaa	gx
	psha
ad_px:	asl	num
	bcc	ad_nx
	jsr	plot
ad_nx:	inc	gx
	pula
	psha
	adda	#7
	cmpa	gx
	bne	ad_px
	pula
	staa	gx
	inc	gy
	dec	hf
	bne	ad_row
	inc	idx
	ldaa	idx
	cmpa	#7
	bne	ad_op
	; lines across, then down
ad_hz:	ldx	eptr
	ldaa	0,x
	inx
	cmpa	#$FF
	beq	ad_vt
	bsr	ad_line
ad_h1:	jsr	plot
	inc	gx
	dec	ghgt
	bne	ad_h1
	bra	ad_hz
ad_vt:	stx	eptr
	ldaa	0,x
	cmpa	#$FF
	beq	ad_end
	inx
	bsr	ad_line
	jsr	vline
	ldx	eptr
	bra	ad_vt
ad_line:
	staa	gx
	ldd	0,x
	staa	gy
	stab	ghgt
	inx
	inx
	stx	eptr
	rts
ad_end:	ldd	#BMP+ALGPOS*8
	std	gdst
	jmp	gshow

; yellow, or red like the cursor while the firmware has Alg selected
algcolor:
	ldab	#A_ALG
	ldaa	fwfld
	cmpa	#ALGFIELD
	bne	ac_new
	ldab	#A_ALGCUR
ac_new:	cmpb	algattr
	beq	ac_end
	stab	algattr
	ldx	#SCR+ALGPOS*2
	ldaa	#ALGROWS
	staa	hf
ac_row:	ldaa	#ALGCOLS
ac_lp:	stab	1,x
	inx
	inx
	deca
	bne	ac_lp
	ldab	#(40-ALGCOLS)*2
	abx
	ldab	algattr
	dec	hf
	bne	ac_row
ac_end:	rts

; 7 x 7 with a margin, bit 6 = left
digits:
	fcb	0,$08,$18,$08,$08,$1C,0
	fcb	0,$3C,$02,$1C,$20,$3E,0
	fcb	0,$3C,$02,$1C,$02,$3C,0
	fcb	0,$24,$24,$3E,$04,$04,0
	fcb	0,$3E,$20,$3C,$02,$3C,0
	fcb	0,$1C,$20,$3C,$22,$1C,0

; ------------------------------------------------------ operator graphs
; One graph is looked at per frame, and drawn again if what it shows has
; changed: the operators', then the pitch EG's if block B shows it.
opgraph:
	ldaa	gop
	inca
	cmpa	#GOP_PEG
	bcs	og_op
	bne	og_first
	tst	pitchview
	bne	og_op
og_first:
	clra
og_op:	staa	gop
	cmpa	#GOP_PEG
	bne	og_ops
	ldx	#FWPEG
	stx	src
	stx	gptr			; (no 9th byte)
	ldaa	#8
	bra	og_cmp
og_ops:
	; what the graph is made of: a copy of it is kept in GKEYS
	tst	opview
	bne	og_ks
	ldab	#21
	mul
	addd	#EDBUF
	std	src
	addd	#OP_RS
	std	gptr			; rate scaling, kept as the 9th byte
	ldaa	#8
	bra	og_cmp
og_ks:	ldab	#43
	mul
	addd	#FWCURVE
	std	src
	ldaa	gop
	ldab	#21
	mul
	addd	#EDBUF+OP_BP		; the break point, as the 43rd
	std	gptr
	ldaa	#42
og_cmp:	staa	cnt
	ldaa	gop
	ldab	#43
	mul
	addd	#GKEYS
	std	dst
	clr	tmp			; nonzero: changed
og_lp:	bsr	og_byte
	dec	cnt
	bne	og_lp
	ldx	gptr
	stx	src
	bsr	og_byte
	ldab	gop
	ldx	#opbits
	abx
	ldaa	0,x
	bita	gdone
	beq	og_draw
	tst	tmp
	beq	og_ret
og_draw:
	oraa	gdone
	staa	gdone
	ldd	#(GCOLS*8<<8)|4
	jsr	gopen
	ldaa	gop
	cmpa	#GOP_PEG
	bne	og_dop
	jsr	pegcurve
	bra	og_show
og_dop:	tst	opview
	bne	og_dk
	jsr	egcurve
	bra	og_show
og_dk:	jsr	kscurve
og_show:
	ldab	gop
	aslb
	ldx	#gplace
	abx
	ldx	0,x
	stx	gdst
	jmp	gshow
og_byte:
	ldx	src
	ldaa	0,x
	inx
	stx	src
	ldx	dst
	cmpa	0,x
	beq	og_eq
	staa	0,x
	inc	tmp
og_eq:	inx
	stx	dst
og_ret:	rts
; by buffer index: OP6 first; then the pitch EG
gplace:	fdb	gcell(18,20),gcell(18,0),gcell(13,20)
	fdb	gcell(13,0),gcell(8,20),gcell(8,0)
	fdb	gcell(2,20)

; dotted line down the graph at gx
dots:	clr	gy
do_lp:	jsr	plot
	ldaa	gy
	adda	#3
	staa	gy
	cmpa	#GBASE
	bcs	do_lp
	rts

; Keyboard scaling: the firmware's own curve for this operator, output
; level included: 43 groups of three notes, 2 * attenuation each. Two
; pixels per group; the last group does not fit. Dots mark the break
; point.
kscurve:
	jsr	gkey
	ldab	42,x
	addb	#17			; (break point + 20) / 3 - 1
	clra
kc_div:	subb	#3
	bcs	kc_bp
	inca
	bra	kc_div
kc_bp:	asla
	staa	gx
	bsr	dots
	clr	gx
	jsr	gkey
	stx	eptr
	ldab	0,x
	bsr	kc_y
	staa	gprev
kc_lp:	ldx	eptr
	ldab	0,x
	inx
	stx	eptr
	bsr	kc_y
	staa	gnow
	ldab	gprev
	staa	gprev
	jsr	gspan			; A, B in either order
	inc	gx
	ldaa	gnow
	tab
	jsr	gspan
	inc	gx
	ldaa	gx
	cmpa	#GCOLS*6
	bne	kc_lp
	rts
; B = 2 * attenuation -> A = pixel row
kc_y:	ldaa	#30
	mul				; 0-29
	inca
	rts

; X = this operator's copy in GKEYS
gkey:	ldaa	gop
	ldab	#43
	mul
	addd	#GKEYS
	std	gptr
	ldx	gptr
	rts

; vertical line at gx through rows A and B
gspan:	cba
	bls	sp_ok
	psha
	tba
	pulb
sp_ok:	staa	gy
	sba
	nega
	inca
	staa	ghgt
	jmp	vline

; Envelope: what the EGS does (sim/egs_model.py), for a note at C3 and
; output level 99. Levels are 24 bits, the EGS's 12-bit level first;
; targets have only the top byte. A pixel column is STEPS steps; the
; time scale sets how far one step goes. The key is released half way.
; The pitch EG shares the loop (from ec_go), with its own steps and rows.
STEPS	equ	8
egcurve:
	ldaa	#GCOLS*3
	staa	gx
	bsr	dots
	jsr	gkey
	stx	eptr
	; rate scaling at C3: (RS * 13) >> 3
	ldaa	8,x
	ldab	#13
	mul
	lsrb
	lsrb
	lsrb
	stab	tmp
	clr	idx
ec_set:	ldx	eptr			; q = rate * 164 >> 8, + rate scaling
	ldaa	0,x
	ldab	#164
	mul
	adda	tmp
	cmpa	#63
	bls	ec_q
	ldaa	#63
ec_q:	psha
	ldab	4,x			; level -> top byte of the target
	ldx	#lowlev
	cmpb	#20
	bcs	ec_low
	ldaa	#99
	sba
	bra	ec_att
ec_low:	abx
	ldaa	0,x
ec_att:	lsra
	psha				; EG level register, 0-63
	asla
	asla
	nega
	adda	#240
	pulb
	cmpb	#60			; 240 - 4 * 60 = 0: the floor
	bcs	ec_t
	ldaa	#1
ec_t:	ldab	idx
	ldx	#egtgt
	abx
	staa	0,x
	pula
	staa	egq-egtgt,x
	ldx	eptr
	inx
	stx	eptr
	inc	idx
	ldaa	idx
	cmpa	#4
	bne	ec_set

	ldd	#0
	std	lev
ec_go:	clr	gx
	clr	lev+2
	clr	stage
	jsr	newstage
ec_col:	ldaa	gx
	cmpa	#GCOLS*3
	bne	ec_run
	ldaa	#3			; key off
	staa	stage
	jsr	newstage
ec_run:	ldaa	lev
	staa	ghi			; range of this column
	staa	glo
	ldaa	#STEPS
	staa	cnt
ec_st:	jsr	eg_step
	ldaa	lev
	cmpa	ghi
	bls	ec_nh
	staa	ghi
ec_nh:	cmpa	glo
	bcc	ec_nl
	staa	glo
ec_nl:	dec	cnt
	bne	ec_st
	ldab	ghi
	bsr	eg_y
	psha
	ldab	glo
	bsr	eg_y
	pulb
	jsr	gspan
	inc	gx
	ldaa	gx
	cmpa	#GCOLS*6
	bne	ec_col
	rts
; B = top byte of a level, 0-240 -> A = pixel row 30-1
eg_y:	ldaa	gop
	cmpa	#GOP_PEG
	bne	ey_op
	jmp	pg_y
ey_op:	ldaa	#31
	mul
	nega
	adda	#GBASE
	rts

; start stage: its target and speed
newstage:
	ldab	gop
	cmpb	#GOP_PEG
	bne	ns_op
	jmp	pg_new
ns_op:	ldab	stage
	ldx	#egtgt
	abx
	ldaa	0,x
	staa	tgt
	ldab	egq-egtgt,x
	; step = (4 + q & 3) * 73 << (q >> 2) + time scale - 3
	tba
	lsra
	lsra
	adda	tscale
	staa	tmp
	andb	#3
	addb	#4
	ldaa	#73
	mul
	std	spd+1
	clr	spd
	ldaa	tmp
	suba	#3
	beq	ns_end
	bcc	ns_up
ns_dn:	lsr	spd+1
	ror	spd+2
	inca
	bne	ns_dn
	rts
ns_up:	asl	spd+2
	rol	spd+1
	rol	spd
	bcs	ns_max
	deca
	bne	ns_up
	rts
ns_max:	ldd	#$FFFF
	std	spd
	stab	spd+2
ns_end:	rts

eg_step:
	ldaa	stage
	cmpa	#3
	bcs	es_go
	bne	ns_end			; finished
	ldaa	gx			; stage 4 waits for the release
	cmpa	#GCOLS*3
	bcs	ns_end
es_go:	ldaa	gop
	cmpa	#GOP_PEG
	bne	es_op
	jmp	pg_step
es_op:	ldaa	lev
	cmpa	tgt
	bcs	es_rise
	ldd	lev+1
	subd	spd+1
	std	lev+1
	ldab	lev
	sbcb	spd
	stab	lev
	bcs	es_low
	cmpb	tgt
	bcs	es_low
	rts
es_low:	ldaa	tgt			; falling ends just below the target
	deca
	staa	lev
	ldd	#$FFFF
	bra	es_set
es_hit:	ldaa	tgt
	staa	lev
	ldd	#0
es_set:	std	lev+1
es_adv:	inc	stage
	ldaa	stage
	cmpa	#4
	beq	es_end
	jmp	newstage
es_end:	rts
	; attack: below 1536 an eighth of the way to the top at a time, drawn
	; at once; then 16 - level / 256 steps
es_rise:
	ldd	lev
	cmpa	#$60
	bcc	es_fac
	coma
	comb
	lsrd
	lsrd
	lsrd
	addd	lev
	std	lev
	cmpa	tgt
	bcs	es_rise
	bra	es_adv
es_fac:	ldab	lev
	lsrb
	lsrb
	lsrb
	lsrb
	negb
	addb	#16
	stab	tmp
es_add:	ldd	lev+1
	addd	spd+1
	std	lev+1
	ldab	lev
	adcb	spd
	stab	lev
	bcs	es_hit
	cmpb	tgt
	bcc	es_hit
	dec	tmp
	bne	es_add
	rts

; Pitch envelope: what v1.8 does (PITCH_EG_PROCESS), from its own rates
; and levels. A level is 16 bits, the level's byte * 128, and moves by the
; rate 186 times a second (6335 cycles, measured) until its top byte gets
; to the target's; lev holds it in 1/256ths. The rows follow the levels
; 0-99 as one edits them, with 50, no change of pitch, in the middle.
PEGSTEP	equ	35			; 256 * 186 Hz * 0.5 s / (84 * STEPS)
pegcurve:
	ldaa	#PEGMID			; dotted line at level 50
	staa	gy
	clr	gx
pc_dot:	jsr	plot
	ldaa	gx
	adda	#4
	staa	gx
	cmpa	#GCOLS*6
	bcs	pc_dot
	ldaa	#GCOLS*3		; and at key off
	staa	gx
	jsr	dots
	jsr	gkey
	stx	eptr
	ldaa	7,x			; it starts at level 4
	clrb
	lsrd
	std	lev
	jmp	ec_go
; B = top byte of a level -> A = pixel row
pg_y:	ldx	#pegrows
	abx
	ldaa	0,x
	rts
pg_new:	ldab	stage
	ldx	eptr
	abx
	ldaa	4,x
	clrb
	lsrd
	std	v16			; target
	ldaa	0,x
	ldab	#PEGSTEP
	mul
	std	spd+1
	clr	spd
	ldaa	tscale
	beq	pg_end
pg_up:	asl	spd+2
	rol	spd+1
	rol	spd
	deca
	bne	pg_up
pg_end:	rts
pg_step:
	ldx	lev
	cpx	v16
	beq	pg_hit
	bcs	pg_rise
	ldd	lev+1
	subd	spd+1
	std	lev+1
	ldab	lev
	sbcb	spd
	stab	lev
	bcs	pg_hit
	cmpb	v16
	bhi	pg_end
	bra	pg_hit
pg_rise:
	ldd	lev+1
	addd	spd+1
	std	lev+1
	ldab	lev
	adcb	spd
	stab	lev
	cmpb	v16
	bcs	pg_end
pg_hit:	ldx	v16
	stx	lev
	clr	lev+2
	jmp	es_adv

; attenuation of EG levels 0-19; from 20 on it is 99 - level
lowlev:	fcb	127,122,118,114,110,107,104,102,100,98
	fcb	96,94,92,90,88,86,85,84,82,81

; -------------------------------------------- Edit page, graph view
; gfield: B = field -> X = its record in the graph view (6 bytes)
gfield:	ldx	#gfl_EG
	tst	opview
	beq	gl_v
	ldx	#gfl_KS
gl_v:	ldaa	#6
	pshx
	mul
	std	gptr
	pula
	pulb
	addd	gptr
	std	gptr
	ldx	gptr
	rts

; readout: the graphs' fourth rows: the parameter that the firmware has
; selected, and the one the editor is heading for
readouts:
	ldaa	#A_VAL
	staa	attr
	ldx	#gplace
ro_clr:	ldd	0,x			; graphics address -> cell address
	lsrd
	lsrd
	addd	#SCR-(BMP/4)+(120+GCOLS)*2
	inx
	inx
	pshx
	std	gptr
	ldx	gptr
	ldab	#6
	stab	cnt
	clra
	ldab	#A_VAL
ro_sp:	std	0,x
	inx
	inx
	dec	cnt
	bne	ro_sp
	pulx
	jsr	gmore
	bne	ro_clr
	ldab	fwfld
	bsr	ro_one
	tst	want
	beq	ro_end
	ldab	target
ro_one:	cmpb	#$FF
	beq	ro_end
	jsr	lfofld			; the LFO and no field have none
	bcc	ro_end
	bsr	gfield
	ldab	4,x
	cmpb	#$FF
	beq	ro_end
	stab	hf
	ldaa	5,x
	staa	arg
	ldd	2,x
	std	v16
	ldx	0,x
	stx	src
	; the name is at the left end of the six cells
	ldd	src
	subd	#SCR
	lsrd
ro_mod:	subd	#20			; column within the block
	bcc	ro_mod
	addb	#20
	subb	#GCOLS
	aslb
	stab	tmp
	ldd	src
	subb	tmp
	sbca	#0
	std	dst
	ldaa	#A_LBL
	staa	attr
	ldaa	v16
	jsr	putc
	ldaa	v16+1
	jsr	putc
	ldaa	#A_VAL
	staa	attr
	ldx	src
	stx	dst
	ldab	hf
	aslb
	ldx	#fmt_tab
	abx
	ldx	0,x
	jmp	0,x
ro_end:	rts

; pixel x -> cell * 8, bit
pixtab:
	fcb	0,$20,0,$10,0,$08,0,$04,0,$02,0,$01
	fcb	8,$20,8,$10,8,$08,8,$04,8,$02,8,$01
	fcb	16,$20,16,$10,16,$08,16,$04,16,$02,16,$01
	fcb	24,$20,24,$10,24,$08,24,$04,24,$02,24,$01
	fcb	32,$20,32,$10,32,$08,32,$04,32,$02,32,$01
	fcb	40,$20,40,$10,40,$08,40,$04,40,$02,40,$01
	fcb	48,$20,48,$10,48,$08,48,$04,48,$02,48,$01
	fcb	56,$20,56,$10,56,$08,56,$04,56,$02,56,$01
	fcb	64,$20,64,$10,64,$08,64,$04,64,$02,64,$01
	fcb	72,$20,72,$10,72,$08,72,$04,72,$02,72,$01
	fcb	80,$20,80,$10,80,$08,80,$04,80,$02,80,$01
	fcb	88,$20,88,$10,88,$08,88,$04,88,$02,88,$01
	fcb	96,$20,96,$10,96,$08,96,$04,96,$02,96,$01
	fcb	104,$20,104,$10,104,$08,104,$04,104,$02,104,$01

; help line (row 24): the firmware's mode, or the edit button selected,
; e.g. "E21 EG Rate     3 OP2"
help:
	ldx	#pos(24,1)
	stx	dst
	ldaa	#A_NAV
	staa	attr
	ldaa	INMODE
	cmpa	#1
	beq	hl_ed
	ldx	#s_play
	tsta
	beq	hl_s
	ldx	#s_func
hl_s:	jsr	puts
	jmp	hl_pad
hl_ed:	ldab	CURPAR
	andb	#31
	ldx	#bflags
	abx
	ldaa	0,x
	staa	hf
	bita	#8			; E17: mode (operator) or sync (voice)
	beq	hl_nm
	clr	hf
	tst	FW_OSC
	bne	hl_syn
	ldaa	#1
	staa	hf
	bra	hl_nm
hl_syn:	ldab	#32
hl_nm:	ldaa	#12
	mul
	addd	#names
	std	tmp
	ldx	tmp
	ldaa	#12
	staa	cnt
	jsr	putn
	ldaa	hf
	bita	#2			; 1-4
	beq	hl_lr
	ldaa	#' '
	jsr	putc
	ldaa	FW_EG
	anda	#3
	adda	#'1'
	jsr	putc
	bra	hl_op
hl_lr:	bita	#4			; left / right
	beq	hl_op
	ldaa	#' '
	jsr	putc
	ldaa	#'L'
	tst	FW_KBD
	beq	hl_l
	ldaa	#'R'
hl_l:	jsr	putc
hl_op:	ldaa	hf
	bita	#1			; operator
	beq	hl_pad
	ldx	#s_op
	jsr	puts
	ldaa	#'6'
	suba	SELOP
	jsr	putc
hl_pad:	ldx	dst			; blank the rest of the old text
	cpx	#pos(24,24)
	bcc	hl_end
	ldaa	#' '
	jsr	putc
	bra	hl_pad
hl_end:	rts

; ------------------------------------------------------ directory names
; Two columns of 16 with a separate loaded marker.
dir_names:
	clra				; a voice from the other memory: go there
	tst	CRTINT
	beq	dn_crt
	inca
dn_crt:	ldab	action
	cmpb	#1
	beq	dn_same			; keep the Store destination visible
	cmpa	prevcrt
	beq	dn_same
	staa	prevcrt
	staa	dirview
dn_same:
	; the title's second word, and how many voices there are
	ldx	#pos(2,10)
	stx	dst
	ldaa	#A_BAND
	staa	attr
	ldaa	#32
	ldx	#s_int
	tst	dirview
	bne	dn_cart
	ldab	STAT
	bitb	#32
	bne	dn_ttl
	clra
	bra	dn_ttl
dn_cart:	ldx	#s_crt
	ldab	STAT
	bitb	#8
	bne	dn_ttl
	clra
	ldx	#s_nocrt
dn_ttl:	ldab	dirmax
	staa	dirmax
	pshb
	tst	notice
	bne	dn_keep
	jsr	puts
dn_keep:	pulb
	tst	dirmax
	beq	dn_clear
	tstb
	bne	dn_active
dn_clear:
	ldx	#pos(19,0)
	stx	lim
	ldx	#pos(3,0)
	ldd	#A_NAME
	jsr	fill
	tst	dirmax
	bne	dn_active
	tst	dirview
	bne	dn_none
	ldaa	STAT
	bita	#8
	bne	dn_inserted
	ldx	#t_empty
	jmp	texts
dn_inserted:
	ldx	#t_inserted
	jmp	texts
dn_none: rts
dn_active:
	ldab	#$FF			; current voice, if it is in this list
	ldaa	prevcrt
	cmpa	dirview
	bne	dn_cur
	ldab	PATCHNO
dn_cur:	stab	cur
	ldaa	action
	cmpa	#1
	beq	dn_go
	cmpb	dirprev			; voice changed: the cursor follows
	bne	dn_seed
	ldaa	dircur
	cmpa	#$FF
	bne	dn_go
dn_seed:
	stab	dirprev
	tst	dirload
	bne	dn_go
	stab	dircur
dn_go:
	ldx	#VOICES+118
	tst	dirview
	beq	dn_src
	ldx	#CART+118
dn_src:	stx	src
	ldx	#pos(3,2)
	stx	dst
	ldaa	#1
	staa	num
	clr	vno

dn_voice:
	; number: two BCD digits
	ldx	dst
	dex
	dex
	dex
	dex
	ldaa	vno
	cmpa	cur
	beq	dn_mark
	ldd	#A_NAME
	bra	dn_marker
dn_mark: ldd	#A_MARK			; amber marker, independent of cursor
dn_marker: std	0,x
	ldaa	vno
	ldab	#A_LBL
	cmpa	dircur
	bne	dn_n1
	ldab	#A_SLOT
dn_n1:	ldx	dst
	ldaa	num
	lsra
	lsra
	lsra
	lsra
	adda	#'0'
	std	0,x
	ldaa	num
	anda	#$0F
	adda	#'0'
	std	2,x
	ldaa	vno
	cmpa	dircur
	beq	dn_gap
	ldab	#A_NAME
dn_gap:	clra
	std	4,x
	std	26,x
	std	28,x
	std	30,x
	std	32,x
	dex
	dex
	std	0,x
	ldx	dst
	stab	attr
	ldab	#6
	abx
	stx	lim			; lim = where the next character goes
	ldaa	#10
	staa	cnt
dn_ch:	ldaa	#'-'
	ldab	vno
	cmpb	dirmax
	bcc	dn_put			; no voice: dashes
	ldx	src
	ldaa	0,x
	inx
	stx	src
	cmpa	#$20			; only printable ASCII
	bcs	dn_sp
	cmpa	#$7F
	bcs	dn_put
dn_sp:	ldaa	#' '
dn_put:	ldab	attr
	ldx	lim
	std	0,x
	inx
	inx
	stx	lim
	dec	cnt
	bne	dn_ch

	; next voice
	ldd	src
	addd	#128-10
	std	src
	ldd	dst
	addd	#80			; next row
	std	dst
	ldaa	num
	adda	#1
	daa
	staa	num
	inc	vno
	ldaa	vno
	cmpa	#16
	bne	dn_c3
	ldx	#pos(3,22)
	stx	dst
dn_c3:	cmpa	#32
	beq	dn_end
	jmp	dn_voice
dn_end:	rts

; ------------------------------------------------------- MIDI channel
midi_ch:
	ldaa	MIDICH
	anda	#$0F
	inca				; 1-16
	ldab	#'0'
	cmpa	#10
	bcs	mc_1
	suba	#10
	ldab	#'1'
mc_1:	adda	#'0'
	psha
	tba
	ldab	#A_BAR
	tst	page
	bne	mc_put
	ldab	#$F1
mc_put:	std	pos(2,37)
	pula
	std	pos(2,38)
	rts

; ------------------------------------------- keyboard owner, LED digits
kbdmode:
	ldx	#pos(1,31)
	stx	dst
	ldaa	#A_TOP
	staa	attr
	ldx	#s_panel
	ldaa	STAT
	bita	#4
	beq	km_s
	ldx	#s_edtr
km_s:	jmp	puts

leds:
	ldaa	LEDL
	bsr	seg2ch
	ldab	#A_TOP
	std	pos(0,7)
	ldaa	LEDR
	bsr	seg2ch
	ldab	#A_TOP
	std	pos(0,8)
	rts

; A = LED segments (active low) -> A = '0'-'9', ' ' when dark, '-' else
seg2ch:
	coma
	anda	#$7F			; ignore the decimal point
	ldx	#segtab
sg_lp:	ldab	0,x
	cmpb	#$FF			; end of table
	beq	sg_bad
	cmpa	0,x
	beq	sg_hit
	inx
	inx
	bra	sg_lp
sg_bad:	ldaa	#'-'
	rts
sg_hit:	ldaa	1,x
	rts

; (segments, char) pairs. The v1.8 firmware's table (TABLE_LED_SEGMENT_
; MAPPING) draws 9 without the bottom segment ($67); $6F and the tailed
; 6/7 shapes are kept too in case another ROM draws them that way.
segtab:	fcb	$3F,'0', $06,'1', $5B,'2', $4F,'3', $66,'4'
	fcb	$6D,'5', $7D,'6', $7C,'6', $07,'7', $27,'7'
	fcb	$7F,'8', $67,'9', $6F,'9', $00,' '
	fcb	$FF

; ---------------------------------------------------------------- texts
s_on:	fcc	"on "
s_off:	fcc	"off"
s_int:	fcc	"Internal  "
	fcb	0
s_crt:	fcc	"Cartridge "
	fcb	0
s_nocrt: fcc	"Empty Slot"
	fcb	0
s_rat:	fcc	"Rat"
s_fix:	fcc	"Fix"
notenm:	fcc	"C C#D D#E F F#G G#A A#B "
wavenm:	fcc	"Tri   SawDn SawUp Square Sine  S/Hold      "
curvenm: fcc	"-LIN-EXP+EXP+LIN"
s_play:	fcc	"Play mode"
	fcb	0
s_func:	fcc	"Function mode"
	fcb	0
s_poly:	fcc	"Poly"
	fcb	0
s_mono:	fcc	"Mono"
	fcb	0
porta_names:
	fdb	s_retain,s_follow,s_fingered,s_fulltime
s_retain:
	fcc	"SUS-KEY P RETAIN"
s_follow:
	fcc	"SUS-KEY P FOLLOW"
s_fingered:
	fcc	"FINGERED PORTA  "
s_fulltime:
	fcc	"FULL TIME PORTA "
s_op:	fcc	" OP"
	fcb	0
s_panel:
	fcc	"Panel "
	fcb	0
s_edtr:	fcc	"Editor"
	fcb	0

t_common:
	fdb	pos(0,31)
	fcb	A_TOP
	fcc	"DX7"
	fcb	0
	fdb	pos(0,1)
	fcb	A_TOP
	fcc	"Voice"
	fcb	0
	fdb	0

; Draw only bindings that belong to the active keyboard layout.
hints:
	ldx	#t_escape
	jmp	texts

reference:
	ldx	#pos(26,0)
	stx	lim
	ldx	#pos(2,0)
	ldd	#A_NAV
	jsr	fill
	ldx	#t_common
	jsr	texts
	ldaa	STAT
	ldx	#t_panelcard
	bita	#4
	beq	h_draw
	ldaa	page
	ldx	#t_dircard
	tsta
	beq	h_draw
	ldx	#t_editcard
	cmpa	#PAGE_FUNC
	bne	h_draw
	ldx	#t_funccard
	jsr	texts
	ldx	#t_fromvoices
	tst	voicepg
	beq	h_draw
	ldx	#t_fromedit
h_draw:	jmp	texts

t_escape:
	fdb	pos(25,25)
	fcb	A_KEY
	fcc	"[Esc] Controls"
	fcb	0
	fdb	0

t_empty:
	fdb	pos(9,13)
	fcb	A_NAME
	fcc	"No bank loaded"
	fcb	0
	fdb	pos(11,2)
	fcb	A_LBL
	fcc	"[F12] MiSTer OSD / Load *.SYX,BIN,ROM"
	fcb	0
	fdb	0

t_inserted:
	fdb	pos(9,10)
	fcb	A_NAME
	fcc	"Cartridge available"
	fcb	0
	fdb	0

t_dircard:
	fdb	pos(2,0)
	fcb	A_HEAD
	fcc	" Voices / Controls          [Esc] Back  "
	fcb	0
	fdb	pos(3,0)
	fcb	A_BAND
	fcc	"  NAVIGATION                            "
	fcb	0
	fdb	pos(10,0)
	fcb	A_BAND
	fcc	"  FUNCTION KEYS                         "
	fcb	0
	fdb	pos(4,2)
	fcb	A_KEY
	fcc	"Arrows"
	fcb	0
	fdb	pos(4,16)
	fcb	A_NAV
	fcc	"Move cursor"
	fcb	0
	fdb	pos(5,2)
	fcb	A_KEY
	fcc	"Enter"
	fcb	0
	fdb	pos(5,16)
	fcb	A_NAV
	fcc	"Load selected voice"
	fcb	0
	fdb	pos(6,2)
	fcb	A_KEY
	fcc	"PgUp / PgDn"
	fcb	0
	fdb	pos(6,16)
	fcb	A_NAV
	fcc	"Switch column"
	fcb	0
	fdb	pos(7,2)
	fcb	A_KEY
	fcc	"Home / End"
	fcb	0
	fdb	pos(7,16)
	fcb	A_NAV
	fcc	"First / last voice"
	fcb	0
	fdb	pos(11,2)
	fcb	A_KEY
	fcc	"F1"
	fcb	0
	fdb	pos(11,16)
	fcb	A_NAV
	fcc	"Edit"
	fcb	0
	fdb	pos(12,2)
	fcb	A_KEY
	fcc	"F2"
	fcb	0
	fdb	pos(12,16)
	fcb	A_NAV
	fcc	"Store in selected slot"
	fcb	0
	fdb	pos(13,2)
	fcb	A_KEY
	fcc	"F3"
	fcb	0
	fdb	pos(13,16)
	fcb	A_NAV
	fcc	"Internal / Cartridge"
	fcb	0
	fdb	pos(14,2)
	fcb	A_KEY
	fcc	"F4"
	fcb	0
	fdb	pos(14,16)
	fcb	A_NAV
	fcc	"Recall last edit"
	fcb	0
	fdb	pos(18,2)
	fcb	A_KEY
	fcc	"Tab"
	fcb	0
	fdb	pos(18,16)
	fcb	A_NAV
	fcc	"Function"
	fcb	0
	fdb	0

t_editcard:
	fdb	pos(2,0)
	fcb	A_HEAD
	fcc	" Edit / Controls            [Esc] Back  "
	fcb	0
	fdb	pos(3,0)
	fcb	A_BAND
	fcc	"  PARAMETERS                            "
	fcb	0
	fdb	pos(10,0)
	fcb	A_BAND
	fcc	"  FUNCTION KEYS                         "
	fcb	0
	fdb	pos(4,2)
	fcb	A_KEY
	fcc	"Arrows"
	fcb	0
	fdb	pos(4,16)
	fcb	A_NAV
	fcc	"Select parameter"
	fcb	0
	fdb	pos(5,2)
	fcb	A_KEY
	fcc	"- / ="
	fcb	0
	fdb	pos(5,16)
	fcb	A_NAV
	fcc	"-1 / +1"
	fcb	0
	fdb	pos(6,2)
	fcb	A_KEY
	fcc	"PgDn / PgUp"
	fcb	0
	fdb	pos(6,16)
	fcb	A_NAV
	fcc	"-10 / +10"
	fcb	0
	fdb	pos(7,2)
	fcb	A_KEY
	fcc	"Home / End"
	fcb	0
	fdb	pos(7,16)
	fcb	A_NAV
	fcc	"Maximum / minimum"
	fcb	0
	fdb	pos(8,2)
	fcb	A_KEY
	fcc	"Shift + 1-6"
	fcb	0
	fdb	pos(8,16)
	fcb	A_NAV
	fcc	"Toggle operator"
	fcb	0
	fdb	pos(11,2)
	fcb	A_KEY
	fcc	"F1"
	fcb	0
	fdb	pos(11,16)
	fcb	A_NAV
	fcc	"Voices"
	fcb	0
	fdb	pos(12,2)
	fcb	A_KEY
	fcc	"F2"
	fcb	0
	fdb	pos(12,16)
	fcb	A_NAV
	fcc	"LFO / Pitch EG"
	fcb	0
	fdb	pos(13,2)
	fcb	A_KEY
	fcc	"F3"
	fcb	0
	fdb	pos(13,16)
	fcb	A_NAV
	fcc	"Envelope / scaling"
	fcb	0
	fdb	pos(14,2)
	fcb	A_KEY
	fcc	"F4"
	fcb	0
	fdb	pos(14,16)
	fcb	A_NAV
	fcc	"Numbers / graphs"
	fcb	0
	fdb	pos(15,2)
	fcb	A_KEY
	fcc	"F5"
	fcb	0
	fdb	pos(15,16)
	fcb	A_NAV
	fcc	"Name voice"
	fcb	0
	fdb	pos(16,2)
	fcb	A_KEY
	fcc	"F6"
	fcb	0
	fdb	pos(16,16)
	fcb	A_NAV
	fcc	"Halve graph time"
	fcb	0
	fdb	pos(17,2)
	fcb	A_KEY
	fcc	"F7"
	fcb	0
	fdb	pos(17,16)
	fcb	A_NAV
	fcc	"Double graph time"
	fcb	0
	fdb	pos(18,2)
	fcb	A_KEY
	fcc	"Tab"
	fcb	0
	fdb	pos(18,16)
	fcb	A_NAV
	fcc	"Function"
	fcb	0
	fdb	0

t_funccard:
	fdb	pos(2,0)
	fcb	A_HEAD
	fcc	" Function / Controls        [Esc] Back  "
	fcb	0
	fdb	pos(3,0)
	fcb	A_BAND
	fcc	"  PARAMETERS                            "
	fcb	0
	fdb	pos(10,0)
	fcb	A_BAND
	fcc	"  FUNCTION KEYS                         "
	fcb	0
	fdb	pos(4,2)
	fcb	A_KEY
	fcc	"Up / Down"
	fcb	0
	fdb	pos(4,16)
	fcb	A_NAV
	fcc	"Select parameter"
	fcb	0
	fdb	pos(5,2)
	fcb	A_KEY
	fcc	"- / ="
	fcb	0
	fdb	pos(5,16)
	fcb	A_NAV
	fcc	"-1 / +1"
	fcb	0
	fdb	pos(6,2)
	fcb	A_KEY
	fcc	"PgDn / PgUp"
	fcb	0
	fdb	pos(6,16)
	fcb	A_NAV
	fcc	"-10 / +10"
	fcb	0
	fdb	pos(7,2)
	fcb	A_KEY
	fcc	"Home / End"
	fcb	0
	fdb	pos(7,16)
	fcb	A_NAV
	fcc	"Maximum / minimum"
	fcb	0
	fdb	pos(11,2)
	fcb	A_KEY
	fcc	"F1"
	fcb	0
	fdb	pos(12,2)
	fcb	A_KEY
	fcc	"F6"
	fcb	0
	fdb	pos(12,16)
	fcb	A_NAV
	fcc	"Mod wheel"
	fcb	0
	fdb	pos(13,2)
	fcb	A_KEY
	fcc	"F7"
	fcb	0
	fdb	pos(13,16)
	fcb	A_NAV
	fcc	"Foot controller"
	fcb	0
	fdb	pos(14,2)
	fcb	A_KEY
	fcc	"F8"
	fcb	0
	fdb	pos(14,16)
	fcb	A_NAV
	fcc	"Aftertouch"
	fcb	0
	fdb	pos(15,2)
	fcb	A_KEY
	fcc	"F9"
	fcb	0
	fdb	pos(15,16)
	fcb	A_NAV
	fcc	"Breath controller"
	fcb	0
	fdb	pos(16,2)
	fcb	A_KEY
	fcc	"Same F6-F9"
	fcb	0
	fdb	pos(16,16)
	fcb	A_NAV
	fcc	"General settings"
	fcb	0
	fdb	pos(18,2)
	fcb	A_KEY
	fcc	"Tab"
	fcb	0
	fdb	0

t_fromvoices:
	fdb	pos(11,16)
	fcb	A_NAV
	fcc	"Edit"
	fcb	0
	fdb	pos(18,16)
	fcb	A_NAV
	fcc	"Voices"
	fcb	0
	fdb	0

t_fromedit:
	fdb	pos(11,16)
	fcb	A_NAV
	fcc	"Voices"
	fcb	0
	fdb	pos(18,16)
	fcb	A_NAV
	fcc	"Edit"
	fcb	0
	fdb	0

t_panelcard:
	fdb	pos(2,0)
	fcb	A_HEAD
	fcc	" DX7 Panel / Controls       [Esc] Back  "
	fcb	0
	fdb	pos(4,2)
	fcb	A_KEY
	fcc	"VOICE AND PARAMETER BUTTONS"
	fcb	0
	fdb	pos(5,2)
	fcb	A_NAV
	fcc	" 1  2  3  4  5  6  7  8       1 -  8"
	fcb	0
	fdb	pos(6,2)
	fcb	A_NAV
	fcc	" Q  W  E  R  T  Y  U  I       9 - 16"
	fcb	0
	fdb	pos(7,2)
	fcb	A_NAV
	fcc	" A  S  D  F  G  H  J  K      17 - 24"
	fcb	0
	fdb	pos(8,2)
	fcb	A_NAV
	fcc	" Z  X  C  V  B  N  M  ,      25 - 32"
	fcb	0
	fdb	pos(10,2)
	fcb	A_KEY
	fcc	"PANEL SWITCHES"
	fcb	0
	fdb	pos(11,2)
	fcb	A_KEY
	fcc	"F1 + button"
	fcb	0
	fdb	pos(11,15)
	fcb	A_NAV
	fcc	"Store voice"
	fcb	0
	fdb	pos(12,2)
	fcb	A_KEY
	fcc	"F2 / F3"
	fcb	0
	fdb	pos(12,15)
	fcb	A_NAV
	fcc	"Protect internal / cart"
	fcb	0
	fdb	pos(13,2)
	fcb	A_KEY
	fcc	"F4 / F5"
	fcb	0
	fdb	pos(13,15)
	fcb	A_NAV
	fcc	"Select operator / Edit"
	fcb	0
	fdb	pos(14,2)
	fcb	A_KEY
	fcc	"F6 / F7"
	fcb	0
	fdb	pos(14,15)
	fcb	A_NAV
	fcc	"Internal / cartridge"
	fcb	0
	fdb	pos(15,2)
	fcb	A_KEY
	fcc	"F8"
	fcb	0
	fdb	pos(15,15)
	fcb	A_NAV
	fcc	"Function"
	fcb	0
	fdb	pos(17,2)
	fcb	A_KEY
	fcc	"- / ="
	fcb	0
	fdb	pos(17,15)
	fcb	A_NAV
	fcc	"No / Yes"
	fcb	0
	fdb	pos(18,2)
	fcb	A_KEY
	fcc	"[ / ]"
	fcb	0
	fdb	pos(18,15)
	fcb	A_NAV
	fcc	"Hold to move slider"
	fcb	0
	fdb	0

t_dir:
	fdb	pos(2,0)
	fcb	A_BAND
	fcc	" Voices /                   "
	fcb	0
	fdb	pos(2,28)
	fcb	$F1
	fcc	" MIDI Ch    "
	fcb	0
	fdb	0

t_edhd:
	fdb	pos(2,0)
	fcb	A_HEAD
	fcc	"Voice Edit          "
	fcb	0
	fdb	pos(2,20)
	fcb	A_BAR
	fcc	"         Midi Ch=   "
	fcb	0
	fdb	0

t_duration:
	fdb	pos(7,20)
	fcb	A_LBL
	fcc	"Width"
	fcb	0
	fdb	0

t_pgraph:
	fdb	pos(3,34)
	fcb	A_LBL
	fcc	"Pitch"
	fcb	0
	fdb	pos(4,34)
	fcb	A_LBL
	fcc	"EG"
	fcb	0
	fdb	0
s_times:
	fcc	"0.5 s"
	fcb	0
	fcc	"1 s  "
	fcb	0
	fcc	"2 s  "
	fcb	0
	fcc	"4 s  "
	fcb	0
	fcc	"8 s  "
	fcb	0
	fcc	"16 s "
	fcb	0

t_func:
	fdb	pos(2,0)
	fcb	A_HEAD
	fcc	"Function           "
	fcb	0
	fdb	pos(2,20)
	fcb	A_BAR
	fcc	"         Midi Ch=   "
	fcb	0
	fdb	pos(5,2)
	fcb	A_LBL
	fcc	"Poly/Mono"
	fcb	0
	fdb	pos(7,2)
	fcb	A_LBL
	fcc	"Pitch Bend Range"
	fcb	0
	fdb	pos(9,2)
	fcb	A_LBL
	fcc	"Pitch Bend Step"
	fcb	0
	fdb	pos(11,2)
	fcb	A_LBL
	fcc	"Portamento Mode"
	fcb	0
	fdb	pos(13,2)
	fcb	A_LBL
	fcc	"Glissando"
	fcb	0
	fdb	pos(15,2)
	fcb	A_LBL
	fcc	"Portamento Time"
	fcb	0
	fdb	0

titles:
	fdb	t_wheel,t_foot,t_breath,t_after
t_wheel:
	fdb	pos(2,0)
	fcb	A_HEAD
	fcc	"Mod Wheel"
	fcb	0
	fdb	0
t_foot:
	fdb	pos(2,0)
	fcb	A_HEAD
	fcc	"Foot Controller"
	fcb	0
	fdb	0
t_after:
	fdb	pos(2,0)
	fcb	A_HEAD
	fcc	"Channel Aftertouch"
	fcb	0
	fdb	0
t_breath:
	fdb	pos(2,0)
	fcb	A_HEAD
	fcc	"Breath Controller"
	fcb	0
	fdb	0
t_controller:
	fdb	pos(2,20)
	fcb	A_BAR
	fcc	"         Midi Ch=   "
	fcb	0
	fdb	pos(7,2)
	fcb	A_LBL
	fcc	"Range"
	fcb	0
	fdb	pos(9,2)
	fcb	A_LBL
	fcc	"Pitch"
	fcb	0
	fdb	pos(11,2)
	fcb	A_LBL
	fcc	"Amplitude"
	fcb	0
	fdb	pos(13,2)
	fcb	A_LBL
	fcc	"EG Bias"
	fcb	0
	fdb	0

t_nofw:
	fdb	pos(9,2)
	fcb	A_HEAD
	fcc	"No firmware loaded."
	fcb	0
	fdb	pos(11,2)
	fcb	A_HEAD
	fcc	"Put boot0.rom (DX7 v1.8) and"
	fcb	0
	fdb	pos(12,2)
	fcb	A_HEAD
	fcc	"boot1.rom (sub-CPU) in games/DX7"
	fcb	0
	fdb	0

	include	"edit_page.inc"

; -------------------------------------------------------------- vectors
	org	$FFEE
	fdb	reset,reset,reset,reset,reset,reset,reset,reset,reset
