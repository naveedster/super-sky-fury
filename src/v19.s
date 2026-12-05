; =====================================================================
; SUPER SKY FURY v1.9: ground objects stay locked to the Mode 7 floor
; =====================================================================

; Ground objects (props, smoke, ground fireballs) are projected from their WORLD position with exact 1/16-px maths,
; every frame, from the same camera state the Mode 7 floor was built from (campx/campy/heading), and shifted by the
; hit shake exactly like the floor is. See docs/TECHNICAL.md "v1.9 ground lock".
PX_PRBD = 70
PX_MAXGLIDED = 3
.ifndef PX_PRB
PX_PRB = PX_PRBD
.endif
.ifndef PX_FORCE
PX_FORCE = 130
.endif
.ifndef PX_SCANAGE
PX_SCANAGE = 12
.endif
.ifndef PX_MAXGLIDE
PX_MAXGLIDE = PX_MAXGLIDED
.endif
.macro TIMEIT_JSL name
.ifdef TIMEIT
  jsl name
.endif
.endmacro
G19_HOR16  = 970              ; floor horizon + calibration, 1/16 px: the lattice test measured the floor 3.35 px above HOR+camH*160/z
G19_XOFS16 = 9                ; ... and 0.56 px to the right (marker centroid convention)

.segment "BSS2"
sc_wx:   .res NSC*2           ; smoke column's world position
sc_wy:   .res NSC*2
en_wx:   .res NEN*2           ; world-locked ground fireballs (enemy slots)
en_wy:   .res NEN*2
en_lk:   .res NEN*2
pe_tab:  .res 8*88            ; per prop (PropOff offset): last exact projection, shake-free (sx16, gy16, loops stamp), for the glide velocity
pv_x:    .res PR_MAX*2        ; glide velocity (1/16 px per frame)
pv_y:    .res PR_MAX*2
pw_x:    .res PR_MAX*2        ; world foot of each listed prop (px, 10 bits): the cheap refresh projects these
pw_y:    .res PR_MAX*2
pn_x16:  .res PR_MAX*2        ; exact screen position in 1/16 px: new list / committed (glide runs on these)
pn_y16:  .res PR_MAX*2
gp_x:    .res PR_MAX*2
gp_y:    .res PR_MAX*2
g_sx16:  .res 2
g_gy16:  .res 2
px_shk:  .res 2               ; hit shake the committed positions include
lt_n:    .res 2               ; bytes in the list being refreshed
gl_cnt:  .res 2               ; frames since the list was last projected
sc_age:  .res 2               ; frames since the last full scan
pxd:     .res 16               ; debug counters (PXDBG): calls, bases active, bases rotated, props scanned, tails
bs_w:    .res NBASE*4            ; per base: frames to skip (it was far outside the view: it cannot get in before then)

; scratch (the v1.8 prop velocity arrays are gone: 32 bytes free in bank 0)
g_zc  = pc_vx+0               ; base centre depth / lateral, 1/16 px
g_xc  = pc_vx+2
g_t5  = pc_vx+4               ; 160*256/z, interpolated
g_zi  = pc_vx+6
g_z16 = pc_vy+0
g_x16 = pc_vy+2
g_sx  = pc_vy+4
g_gy  = pc_vy+6
g_a   = pn_vx_t+0
g_s0  = pn_vx_t+2
g_r0  = pn_vx_t+4
g_r1  = pn_vx_t+6
g_sn  = pn_vy_t+0             ; |sin| * 16, |cos| * 16
g_cs  = pn_vy_t+2
g_xi  = pn_vy_t+4
g_wx  = pr_t
g_wy  = pr_sg

.segment "XCODE"
; A = signed rel (|rel| < 1024) -> t_ps = rel*sin/16, t_pc = rel*cos/16 (1/16 px, signed, truncated toward zero)
G19_Rel16:
  sta m_sign
  cmp #$8000
  bcc :+
  eor #$FFFF
  inc a
: sta m_a
  A8
  sta WRMPYA
  lda abs_sin
  sta WRMPYB
  A16
  nop
  nop
  lda RDMPYL
  lsr
  lsr
  lsr
  lsr
  sta t_ps
  A8
  lda abs_cos
  sta WRMPYB
  A16
  nop
  nop
  lda RDMPYL
  lsr
  lsr
  lsr
  lsr
  sta t_pc
  lda m_a
  xba
  and #$00FF
  beq @nohi
  tax
@hi:
  lda t_ps
  clc
  adc g_sn
  sta t_ps
  lda t_pc
  clc
  adc g_cs
  sta t_pc
  dex
  bne @hi
@nohi:
  lda m_sign
  eor sinv
  bpl :+
  lda t_ps
  eor #$FFFF
  inc a
  sta t_ps
: lda m_sign
  eor cosv
  bpl :+
  lda t_pc
  eor #$FFFF
  inc a
  sta t_pc
: rts

; per frame: |sin|*16, |cos|*16 for G19_Rel16
G19_Init:
  lda abs_sin
  asl
  asl
  asl
  asl
  sta g_sn
  lda abs_cos
  asl
  asl
  asl
  asl
  sta g_cs
  rts

; A = |a| (<= ~12000), g_t5 = 160*256/z -> A = (a * t5) >> 8  (16-bit result: 1/16 px when a is 1/16 px)
G19_MulT5:
  sta g_a
  A8
  sta WRMPYA
  lda g_t5
  sta WRMPYB
  A16
  nop
  nop
  lda RDMPYL                 ; a0 * t0
  xba
  and #$00FF
  sta g_r0
  A8
  lda g_t5+1
  sta WRMPYB
  A16
  nop
  nop
  lda RDMPYL                 ; a0 * t1
  clc
  adc g_r0
  sta g_r0
  A8
  lda g_a+1
  sta WRMPYA
  lda g_t5
  sta WRMPYB
  A16
  nop
  nop
  lda RDMPYL                 ; a1 * t0
  clc
  adc g_r0
  sta g_r0
  A8
  lda g_t5+1
  sta WRMPYB
  A16
  nop
  nop
  lda RDMPYL                 ; a1 * t1, shifted 8
  xba
  and #$FF00
  clc
  adc g_r0
  rts

; g_z16 / g_x16 (camera space, 1/16 px) -> g_zi (px), g_xi (px), g_t5, pr_hs, g_sx (screen x of the foot, hit shake
; included), g_gy (screen y of the foot). Carry clear: behind the camera / too close / far off to the side.
G19_Tail:
  bra @t0
@no:
  clc
  rts
@t0:
  lda g_z16
  bmi @no
  lsr
  lsr
  lsr
  lsr
  sta g_zi
  cmp #14
  bcc @no
  cmp #1279
  bcs @no
  lda g_x16
  bpl :+
  eor #$FFFF
  inc a
: sta g_a                    ; |x16|
  lda g_z16
  asl
  clc
  adc #512
  cmp g_a
  bcc @no                    ; more than ~63 degrees off to the side
  lda g_zi                   ; 160*256/z, interpolated between whole z steps
  asl
  tax
  lda f:RecipTab,x
  sta g_r0
  sec
  sbc f:RecipTab+2,x
  A8
  sta WRMPYA
  lda g_z16
  and #15
  sta WRMPYB
  A16
  nop
  nop
  lda RDMPYL
  lsr
  lsr
  lsr
  lsr
  eor #$FFFF
  sec
  adc g_r0
  sta g_t5
  sta t5
  lsr
  lsr
  lsr
  lsr
  sta pr_hs
  lda g_a
  jsr G19_MulT5              ; |x| * 160/z, 1/16 px
  ldx g_x16
  bpl :+
  eor #$FFFF
  inc a
: clc
  adc #G19_XOFS16+2048       ; (+128 px)
  sta g_r1
  lda c_shk                  ; the floor shakes with BG1HOFS, so does everything standing on it
  asl
  asl
  asl
  asl
  eor #$FFFF
  sec
  adc g_r1
  sta f:g_sx16
  clc
  adc #8
  ASR4
  sta g_sx
  lda g_x16
  ASR4
  sta g_xi
  ldx lev                    ; foot row: horizon + camera height * 160/z
  lda f:CamH,x
  and #$00FF
  A8
  sta WRMPYA
  lda g_t5
  sta WRMPYB
  A16
  nop
  nop
  lda RDMPYL
  lsr
  lsr
  lsr
  lsr
  sta g_s0
  A8
  lda g_t5+1
  sta WRMPYB
  A16
  nop
  nop
  lda RDMPYL
  asl
  asl
  asl
  asl
  clc
  adc g_s0
  clc
  adc #G19_HOR16
  sta f:g_gy16
  clc
  adc #8
  lsr
  lsr
  lsr
  lsr
  sta g_gy
  sec
  rts

; ---------------------------------------------------------------- ground props (chase view): towers, fuel tanks, AA bunkers
; v1.9: every prop in range is projected EVERY frame from its world position (base centre rotated exactly, the prop's own
; offset from the exact pre-rotated table), nearest four drawn. (v1.8 projected every 2nd frame and only when the frame
; load was low, otherwise the props "glided" on a screen velocity: in busy flight they never got a fresh projection.)
X19_Reset:                   ; new game / restart / stage start: forget glide records and base waits
  php
  rep #$30
  ldx #0
  lda #$8000
: sta f:pe_tab+4,x
  inx
  inx
  inx
  inx
  inx
  inx
  inx
  inx
  cpx #8*88
  bcc :-
  ldx #0
  lda #0
: sta f:bs_w,x
  inx
  inx
  cpx #NBASE*4
  bcc :-
  sta f:gl_cnt
  sta f:px_shk
  plp
  rtl

X19_Props:
.ifdef PXLOAD
  jsl T_LoadNow
  sta pr_ld
.endif
.ifdef PXDBG
  lda f:pxd+0
  inc a
  sta f:pxd+0
.endif
  lda b_gfx
  beq :+
  stz pc_n
  jmp @x
: jsl T_LoadNow               ; frame time so far (scanlines): a heavy frame glides the props on their measured velocity,
  sta pr_ld                  ; but never more than PX_MAXGLIDE frames running (v1.8's gate was 90 lines: in a real fight
  lda f:gl_cnt               ; the props were hardly ever projected, and the glide ran away)
  inc a
  sta f:gl_cnt
  lda f:sc_age
  inc a
  sta f:sc_age
  lda pc_n
  bne @have
  lda f:sc_age               ; nothing in view: look again every PX_SCANAGE frames (an empty scan is not free; a prop
  cmp #PX_SCANAGE            ; first seen up to that many frames late is still far away and tiny)
  bcc :+
  jmp @exact
: jmp @x
@have:
  lda f:gl_cnt               ; ---- how long has the list been gliding?
  cmp #PX_MAXGLIDE+1
  bcs :+
  jmp @glide
: lda f:sc_age               ; a busy frame that is due: the cheap refresh (the listed props only) most of the time,
  cmp #PX_SCANAGE            ; a full scan now and then (new props coming into view)
  bcc @dolite
  lda pr_ld
  cmp #PX_FORCE
  bcs @dolite
  jmp @exact
@dolite:
  jmp @lite
@glide:
  lda f:px_shk               ; (the committed x includes -shake; a new shake moves the floor, and them, again)
  sec
  sbc c_shk
  asl
  asl
  asl
  asl
  sta g_a
  ldx #0
  ldy pc_n
: lda f:gp_x,x
  clc
  adc f:pv_x,x
  clc
  adc g_a
  sta f:gp_x,x
  clc
  adc #8
  ASR4
  sta pc_sx,x
  lda f:gp_y,x
  clc
  adc f:pv_y,x
  sta f:gp_y,x
  clc
  adc #8
  ASR4
  sta pc_gy,x
  inx
  inx
  dey
  bne :-
  lda c_shk
  sta f:px_shk
  jmp @em
@lite:                       ; ---- cheap refresh: the listed props, exact, from their stored world feet (no scan)
  lda #0
  sta f:gl_cnt
  jsr G19_Init
  ldx lev
  lda f:CamH,x
  and #$00FF
  sta pr_ch
  lda pc_n
  asl
  sta f:lt_n                 ; (bytes)
  stz pr_k                   ; in
  stz pr_i                   ; out
@ll:
  lda pr_k
  cmp f:lt_n
  bcc :+
  jmp @lfin
: tax
  lda f:pw_x,x
  sec
  sbc campx
  and #$03FF
  cmp #$0200
  bcc :+
  ora #$FC00
: sta pr_dx
  lda f:pw_y,x
  sec
  sbc campy
  and #$03FF
  cmp #$0200
  bcc :+
  ora #$FC00
: sta pr_dy
  jsr G19_Rel16
  lda t_ps
  sta pr_r1
  lda t_pc
  sta pr_r0
  lda pr_dx
  jsr G19_Rel16
  lda t_ps
  sec
  sbc pr_r0
  sta g_z16
  lda t_pc
  clc
  adc pr_r1
  sta g_x16
  jsr G19_Tail
  bcs :+
  jmp @ldrop
: lda g_sx
  cmp #.loword(-16)
  bcs :+
  cmp #272
  bcc :+
  jmp @ldrop
: lda g_gy
  cmp #232
  bcc :+
  jmp @ldrop

: ldx pr_k                   ; keep: the committed entry is updated in place (moved down if an earlier one dropped out)
  ldy pr_i
  lda g_sx
  sta pc_sx,y
  lda g_gy
  sta pc_gy,y
  lda g_zi
  sta pc_z,y
  lda g_xi
  sta pc_x,y
  cpx pr_i
  beq @lsame
  lda pc_id,x
  sta pc_id,y
  lda pc_u,x
  sta pc_u,y
  lda pc_fr,x
  sta pc_fr,y
  lda pc_mil,x
  sta pc_mil,y
  lda f:pw_x,x
  sta g_r0
  lda f:pw_y,x
  sta g_r1
  phx
  tyx
  lda g_r0
  sta f:pw_x,x
  lda g_r1
  sta f:pw_y,x
  plx
@lsame:
  phx
  tyx
  lda f:g_sx16
  sta f:pn_x16,x
  lda f:g_gy16
  sta f:pn_y16,x
  plx
  inc pr_i
  inc pr_i
  bra @lnx
@ldrop:
  ldx pr_k
  lda pc_mil,x
  beq @lnx
  dec pc_nmil
@lnx:
  inc pr_k
  inc pr_k
  jmp @ll
@lfin:
  lda pr_i
  sta g_a
  lsr
  sta pc_n
  lda c_shk
  sta f:px_shk
  jmp @vel
@exact:
  lda #0
  sta f:gl_cnt
  sta f:sc_age
  stz pr_n
  stz pr_acc                 ; (PropHits corrects the depth by the travel since this projection)
  jsr G19_Init
  ldx lev
  lda f:CamH,x
  and #$00FF
  sta pr_ch
  lda abs_cos                ; bases behind the camera's half-plane skip the rotation
  cmp abs_sin
  lda #0
  bcs :+
  lda #2
: sta pr_ax
  lda heading                ; this heading's pre-rotated prop offsets (dz16, dx16 words)
  xba
  and #$00FF
  pha
  and #$007F
  A8
  sta WRMPYA
  lda #NPROPS*4
  sta WRMPYB
  A16
  nop
  nop
  lda RDMPYL
  clc
  adc #.loword(PropRot)
  sta pr_rp
  pla
  asl
  xba
  and #$0001
  clc
  adc #^PropRot
  A8
  sta pr_rp+2
  A16
  lda cur_map
  beq :+
  lda #NBASE*8
: sta pr_b
  clc
  adc #NBASE*8
  sta pr_be
  TIMEIT_JSL T3B
@bl:                         ; ---- bases: box tests, then one exact rotation for the centre
.ifdef PX_NOBASES
  jmp @done
.endif
  lda pr_b
  lsr
  lsr
  tax
  lda f:bs_w,x
  beq @act
  dec a
  sta f:bs_w,x
  jmp @bn
@act:
.ifdef PXDBG
  lda f:pxd+2
  inc a
  sta f:pxd+2
.endif
  ldx pr_b
  lda f:BaseMap0+4,x
  bne :+
  jmp @bn
: lda f:BaseMap0+2,x
  sec
  sbc campy
  and #$03FF
  cmp #$0200
  bcc :+
  ora #$FC00
: sta pr_dy
  ldy pr_ax                  ; cos-major heading: behind when dy * sgn(cos) > 64
  bne @dyk
  bit cosv
  bpl :+
  eor #$FFFF
  inc a
: sec
  sbc #65
  bmi @dyk
  lda #1
  jmp @bwset
@dyk:
  lda pr_dy
  bpl :+
  eor #$FFFF
  inc a
: cmp #440
  bcc :+
  sec
  sbc #440
  jmp @bwd
: lda f:BaseMap0,x
  sec
  sbc campx
  and #$03FF
  cmp #$0200
  bcc :+
  ora #$FC00
: sta pr_dx
  ldy pr_ax                  ; sin-major heading: behind when dx * sgn(sin) < -64
  beq @dxk
  bit sinv
  bpl :+
  eor #$FFFF
  inc a
: clc
  adc #64
  bpl @dxk
  lda #1
  jmp @bwset
@dxk:
  lda pr_dx
  bpl :+
  eor #$FFFF
  inc a
: cmp #440
  bcc :+
  sec
  sbc #440
  jmp @bwd
: .ifdef PXDBG
  lda f:pxd+4
  inc a
  sta f:pxd+4
.endif
  lda pr_dy
.ifdef PX_REL2
  jsr G19_Rel16
  lda pr_dy
.endif
  jsr G19_Rel16
  lda t_ps
  sta pr_r1                  ; dy * sin
  lda t_pc
  sta pr_r0                  ; dy * cos
  lda pr_dx
  jsr G19_Rel16
  lda t_ps
  sec
  sbc pr_r0
  sta g_zc                   ; centre depth (1/16 px)
  lda t_pc
  clc
  adc pr_r1
  sta g_xc                   ; centre lateral
  lda g_zc
  ASR4
  sta pr_cz
  lda g_xc
  ASR4
  sta pr_cx
  bpl :+
  eor #$FFFF
  inc a
: sec                        ; how far outside the view is the base's centre? (px, <= 0: some of it may be in view)
  sbc #96
  sec
  sbc pr_cz
  sta g_a                    ; |x| - 96 - z
  lda #.loword(-64)
  sec
  sbc pr_cz
  cmp g_a
  bmi :+
  sta g_a                    ; -64 - z
: lda pr_cz
  sec
  sbc #470
  cmp g_a
  bmi :+
  sta g_a                    ; z - 470
: lda g_a
  bmi @bv
  beq @bv
  lsr                        ; the view sweeps at most ~30 px per frame: out/32 frames it cannot reach it
  lsr
  lsr
  lsr
  lsr
  cmp #8
  bcc :+
  lda #8
: pha
  lda pr_b
  lsr
  lsr
  tax
  pla
  sta f:bs_w,x
  jmp @bn
@bv:
.ifdef PX_NOPROPS
  jmp @bn
.endif
  ldx pr_b
  lda f:BaseMap0+4,x
  sta pr_k
  lda f:BaseMap0+6,x
  sta pr_i
@pl:                         ; ---- props of this base
  ldx pr_i
  lda f:PropOff+4,x          ; destroyed military props stay down
  cmp #3
  bne @alv
  txa
  jsr PrBit
  and pr_dead,x
  beq :+
  jmp @pn
: ldx pr_i
@alv:
.ifdef PXDBG
  lda f:pxd+6
  inc a
  sta f:pxd+6
.endif
  txa
  lsr
  tay
  lda [pr_rp],y              ; dz16 = (ox*S - oy*C) / 16
  clc
  adc g_zc
  sta g_z16
  bmi @pnj
  lsr
  lsr
  lsr
  lsr
  sta pr_z
  cmp #28
  bcs :+
@pnj:
  jmp @pn
: cmp #400
  bcc :+
  jmp @pn
: iny
  iny
  lda [pr_rp],y              ; dx16 = (ox*C + oy*S) / 16
  clc
  adc g_xc
  sta g_x16
  ASR4
  bpl :+
  eor #$FFFF
  inc a
: sta x_t                    ; |x|
  lda pr_z                   ; in view: |x| < 0.8 z + 24
  lsr
  lsr
  sta pr_r0
  lsr
  lsr
  clc
  adc pr_r0
  eor #$FFFF
  sec
  adc pr_z
  clc
  adc #24
  cmp x_t
  bcs :+
  jmp @pn
: .ifdef PXDBG
  lda f:pxd+8
  inc a
  sta f:pxd+8
.endif
  jsr G19_Tail
.ifdef PX_TAIL2
  jsr G19_Tail
.endif
  bcs :+
  jmp @pn
: lda g_sx
  cmp #.loword(-16)
  bcs :+
  cmp #272
  bcc :+
  jmp @pn
: lda g_gy
  cmp #232
  bcc :+
  jmp @pn
: lda #1                     ; (pr_sg: 1 = new entry, 0 = replaces the farthest)
  sta pr_sg
  lda pr_n
  cmp #PR_MAX
  bcc @app
  ldy #0                     ; list full: the nearest PR_MAX stay, the farthest goes
  lda pn_z
  sta g_a
  ldx #2
@fm:
  lda pn_z,x
  cmp g_a
  bcc :+
  sta g_a
  txy
: inx
  inx
  cpx #PR_MAX*2
  bcc @fm
  lda g_zi
  cmp g_a
  bcc :+
  jmp @pn
: stz pr_sg
  bra @fill
@app:
  asl
  tay
@fill:
  ldx pr_i
  txa
  sta pn_id,y
  lda g_sx
  sta pn_sx,y
  lda g_gy
  sta pn_gy,y
  phx
  tyx
  lda f:g_sx16
  sta f:pn_x16,x
  lda f:g_gy16
  sta f:pn_y16,x
  plx
  phx                        ; world foot = base centre + the prop's offset
  ldx pr_b
  lda f:BaseMap0,x
  sta g_r0
  lda f:BaseMap0+2,x
  sta g_r1
  plx
  lda f:PropOff,x
  clc
  adc g_r0
  and #$03FF
  sta g_r0
  lda f:PropOff+2,x
  clc
  adc g_r1
  and #$03FF
  sta g_r1
  phx
  tyx
  lda g_r0
  sta f:pw_x,x
  lda g_r1
  sta f:pw_y,x
  plx
  lda g_zi
  sta pn_z,y
  lda g_xi                   ; lateral, for the every-frame hit test
  sta pn_x,y
  lda #$FFFF
  sta pn_u,y
  lda f:PropOff+4,x
  sta x_t                    ; type
  lda pr_hs
.ifdef NOPNEAR
  cmp #$7FFF
.else
  cmp #12
.endif
  bcc @mid
  ; near: 32 yaws, streamed (the mid-size frame stands in until the slot is loaded)
  lda f:PropOff+6,x
  xba
  asl
  asl
  asl
  asl
  sec
  sbc heading
  clc
.ifdef PROP16
  adc #$0800
.else
  adc #$0400
.endif
  xba
  lsr
  lsr
  lsr
.ifdef PROP16
  and #$001E
.else
  and #$001F
.endif
  sta pr_m
  lda stage
  asl
  asl
  adc x_t
  asl
  tax
  lda f:StageMod,x
  clc
  adc pr_m
  sta pn_u,y
@mid0:
  lda x_t
  clc
  adc #F_PRM0
  bra @st
@mid:
  cmp #6
  bcs @mid0
  lda x_t
  clc
  adc #F_PRF0
@st:
  sta pn_fr,y
  lda x_t                    ; military props take gunfire
  cmp #3
  bne :+
  lda pr_hs
  cmp #5
  bcc :+
  clc                        ; (hits are tested every frame: PropHits, src/v14.s)
  bcc :+
  lda #$FFFF
  sta pn_u,y
  lda #F_X16C
  sta pn_fr,y
: lda pr_sg
  beq @pn
  inc pr_n
@pn:
  lda pr_i
  clc
  adc #8
  sta pr_i
  dec pr_k
  beq @bn
  jmp @pl
@bwd:                        ; A = how far out (px): wait that/4 frames (the camera moves < 4 px per frame)
  lsr
  lsr
  cmp #8
  bcc @bwset
  lda #8
@bwset:
  pha
  lda pr_b
  lsr
  lsr
  tax
  pla
  sta f:bs_w,x
@bn:
  lda pr_b
  clc
  adc #8
  sta pr_b
  cmp pr_be
  beq @done
  jmp @bl
@done:
  TIMEIT_JSL T3E
  TIMEIT_JSL T4B
  stz pc_nmil                ; PcMil counts them again
  lda pr_n
  asl
  sta g_a
  ldx #0                     ; commit
: cpx g_a
  beq :+
  lda pn_id,x
  sta pc_id,x
  lda pn_sx,x
  sta pc_sx,x
  lda pn_gy,x
  sta pc_gy,x
  lda pn_u,x
  sta pc_u,x
  lda pn_fr,x
  sta pc_fr,x
  lda pn_z,x
  sta pc_z,x
  lda pn_x,x
  sta pc_x,x
  jsr PcMil                  ; a standing military target? (for PropHits)
  inx
  inx
  bra :-
: lda pr_n
  sta pc_n
  lda c_shk
  sta f:px_shk
@vel:
  lda c_shk                  ; ---- glide velocity: shake-free movement since this prop was last projected exactly
  asl
  asl
  asl
  asl
  sta g_r1                   ; shake in 1/16 px
  ldx #0
@vl:
  cpx g_a
  bne :+
  jmp @vd
: lda f:pn_x16,x
  sta f:gp_x,x
  lda f:pn_y16,x
  sta f:gp_y,x
  stz g_xi
  stz pr_k
  lda pc_id,x
  tay                        ; the prop's PropOff offset indexes its last-projection record
  phx
  tyx
  lda loops
  sec
  sbc f:pe_tab+4,x
  plx
  sta g_s0                   ; frames since then
  cmp #1
  bcc @vf
  cmp #9
  bcs @vf
  lda f:gp_x,x
  clc
  adc g_r1
  phx
  tyx
  sec
  sbc f:pe_tab,x
  plx
  jsr @ediv
  jsr @vclamp
  sta g_xi
  lda f:gp_y,x
  phx
  tyx
  sec
  sbc f:pe_tab+2,x
  plx
  jsr @ediv
  jsr @vclamp
  sta pr_k
@vf:
  lda g_xi
  sta f:pv_x,x
  lda pr_k
  sta f:pv_y,x
  lda f:gp_x,x               ; this projection becomes the record
  clc
  adc g_r1
  sta g_wx
  lda f:gp_y,x
  sta g_wy
  phx
  tyx
  lda g_wx
  sta f:pe_tab,x
  lda g_wy
  sta f:pe_tab+2,x
  lda loops
  sta f:pe_tab+4,x
  plx
  inx
  inx
  jmp @vl
@vclamp:                     ; |v| > 12 px per frame is a prop that left and re-entered: no velocity
  cmp #$8000
  bcc :+
  cmp #.loword(-192)
  bcs :++
  lda #0
  rts
: cmp #192
  bcc :+
  lda #0
: rts
@ediv:                       ; A = delta / frames elapsed (g_s0): delta * (256/n) >> 8 (keeps X, Y)
  sta g_cs                   ; (the refresh cadence makes n = 4 the usual case: shifts)
  lda g_s0
  cmp #4
  bne :+
  lda g_cs
  cmp #$8000
  ror
  cmp #$8000
  ror
  rts
: cmp #2
  bne :+
  lda g_cs
  cmp #$8000
  ror
  rts
: cmp #1
  bne :+
  lda g_cs
  rts
: lda g_cs
  phy
  ldy g_s0
  cpy #2
  bcs :+
  ply
  rts
: stz g_gy                   ; sign
  cmp #$8000
  bcc :+
  eor #$FFFF
  inc a
  dec g_gy                   ; (nonzero = negative)
: sta g_sx                   ; |delta|
  cpy #17
  bcc :+
  ldy #16
: phx
  tyx
  lda f:@invt,x
  plx
  and #$00FF
  sta g_cs
  A8
  sta WRMPYA
  lda g_sx
  sta WRMPYB
  A16
  nop
  nop
  lda RDMPYL                 ; lo * inv
  xba
  and #$00FF
  sta g_r0
  A8
  lda g_cs
  sta WRMPYA
  lda g_sx+1
  sta WRMPYB
  A16
  nop
  nop
  lda RDMPYL                 ; hi * inv
  clc
  adc g_r0
  ldy g_gy
  beq :+
  eor #$FFFF
  inc a
: ply
  rts
@invt:                      ; 256 / n  (n = 0..16; n = 1 never used)
  .byte 0,255,128,85,64,51,43,37,32,28,26,23,21,20,18,17,16
@vd:
  TIMEIT_JSL T4E
  stz pr_i
@em:
  stz pr_i                   ; ---- draw the list
.ifdef PX_NOEMIT
  jmp @x
.endif
.ifdef PROPHIDE                ; test builds: props not drawn, the floor marker under each one shows
  jmp @x
.endif
@el:
  lda pr_i
  cmp pc_n
  bne :+
  jmp @x
:
  asl
  tax
  lda pc_sx,x
  sta sx
  cmp #.loword(-16)
  bcs :+
  cmp #272
  bcs @en
: lda pc_gy,x
  cmp #232
  bcs @en
  lda #$0C                   ; olive enemy palette
  ora obj_pri
  sta o_a
  lda pc_z,x
  sta t1
  lda pc_u,x
  cmp #$FFFF
  beq @es
  phx
  jsr SlotGet
  plx
  cmp #$FFFF
  beq @es
  clc
  adc #F_SLOT0
  pha
  lda pc_gy,x
  sec
  sbc #13
  bra @ea
@es:
  lda pc_fr,x
  pha
  lda pc_gy,x
  sec
  sbc #5
@ea:
  sta sy
  pla
  jsl T_AddObj
@en:
  inc pr_i
  bra @el
@x:
  inc ss_fc
  rtl

.ifdef GLTEST
; ---- test builds only: what the NMI committed with this frame (read by tools/gltest.py through TRACE)
.segment "BSS2"
glc:      .res 64*2                  ; committed log block (word 0 = nmi_count of the committing NMI)
glb:      .res 64*2                  ; staged log of the frame being built (main loop runs Physics for the NEXT frame while this
                                     ; one waits for its NMI, so the live camera variables are no longer this frame's at commit time)
.segment "CODE"
GlCommit:                            ; NMI, A16: called when a built frame is committed
  ldx #0
: lda f:glb,x
  sta f:glc,x
  inx
  inx
  cpx #64*2
  bcc :-
  lda nmi_count
  sta f:glc+0
  rts
GlSnap:                              ; main loop, A16: the frame is built and goes to the NMI
  lda nmi_count
  sta f:glb+0
  lda frame
  sta f:glb+2
  lda campx
  sta f:glb+4
  lda campy
  sta f:glb+6
  lda c_m7x
  sta f:glb+8
  lda c_m7y
  sta f:glb+10
  lda c_hofs
  sta f:glb+12
  lda c_vofs
  sta f:glb+14
  lda sinv
  sta f:glb+16
  lda cosv
  sta f:glb+18
  lda heading
  sta f:glb+20
  lda lev
  sta f:glb+22
  lda tbl_key
  sta f:glb+24
  lda tbl_late
  sta f:glb+26
  lda c_shk
  sta f:glb+28
  lda view
  sta f:glb+30
  lda pc_n
  sta f:glb+32
  lda b_gfx
  sta f:glb+34
  ldx #0
: lda pc_id,x
  sta f:glb+36,x
  lda pc_sx,x
  sta f:glb+44,x
  lda pc_gy,x
  sta f:glb+52,x
  lda pc_u,x
  sta f:glb+60,x
  inx
  inx
  cpx #PR_MAX*2
  bcc :-
  lda camu_x
  sta f:glb+68
  lda camu_y
  sta f:glb+70
  lda posx
  sta f:glb+72
  lda posy
  sta f:glb+74
  lda f:pv_x
  sta f:glb+76
  lda f:pv_y
  sta f:glb+78
  lda f:gl_cnt
  sta f:glb+80
  lda f:gp_x
  sta f:glb+82
  lda f:gp_y
  sta f:glb+84
  rts
.endif
.segment "CODE"                ; (what follows in main.s lives in bank 0)
.ifdef TIMEIT
T3B:
  php
  rep #$30
  TBEG 3
  plp
  rtl
T3E:
  php
  rep #$30
  TEND 3
  plp
  rtl
T4B:
  php
  rep #$30
  TBEG 4
  plp
  rtl
T4E:
  php
  rep #$30
  TEND 4
  plp
  rtl
.endif
