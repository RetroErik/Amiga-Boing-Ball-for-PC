; ============================================
; Amiga Boing Ball Demo - ACV-1030 Port
; By Retro Erik, 2026
;
; Focused port of PC1-Boing.asm to the ACV-1030 hidden mode.
; Optimized: incremental rotation (ADD instead of IMUL
; per pixel) + compute-once/write-twice scanline buffer.
; The hidden framebuffer pixel format remains unchanged.
;
; Controls: ESC = quit, SPACE = grid on/off,
;           S = vsync on/off, D = trail on/off
;
; Note: None of the toggles change speed noticeably.
; The bottleneck is the per-pixel sphere mapping in
; draw_ball (.get_checker) — ~2500 IMUL/table ops per
; frame. The 16KB RAM copies (grid restore, VRAM flip)
; are fast by comparison.
; Assemble: nasm -f bin ACV-Boing.asm -o ACVBoing.COM
; ============================================

[BITS 16]
CPU 286
[ORG 0x0100]

; --- ACV-1030 porting assumptions ---
; Ports: ACV-1030 requires DX-based access to full 0x3D8/0x3D9/0x3DD/0x3DE
;        addresses; the PC1 short aliases are not used here.
; Timing: BIOS mode 4 establishes CGA timing, then reg 0x67=0x18 selects an
;         8-bit, non-paged bus and reg 0x65=0x01 selects 200-line NTSC color CRT.
; VRAM: The documented ACV-1030 color/graphics window is B800h. Packed nibbles
;       retain CGA interlace: even lines at 0x0000, odd lines at 0x2000.
; Palette: The V6355 palette stream changes composite output only; CGA/TTL
;          output remains fixed IRGB for the same pixel indexes.
; CPU: This COM is assembled for an Intel 80286; it uses no V40-only or 386 code.

; --- Screen geometry ---
SCREEN_WIDTH    equ 160
SCREEN_HEIGHT   equ 200
VRAM_SEGMENT    equ 0xB800
ODD_BANK        equ 0x2000      ; Odd scanline bank offset
BYTES_PER_ROW   equ 80          ; 160 pixels / 2 pixels per byte

; --- ACV-1030 V6355D ports (always accessed through DX) ---
PORT_MODE        equ 0x3D8
PORT_COLOR       equ 0x3D9
PORT_REG_ADDR    equ 0x3DD
PORT_REG_DATA    equ 0x3DE

; --- Palette indices ---
COLOR_BG        equ 0           ; Black background
COLOR_GRID      equ 1           ; Grid lines (purple/blue)
COLOR_RED       equ 2           ; Red checkers
COLOR_WHITE     equ 3           ; White checkers

; --- Ball parameters (halved for 160-wide screen) ---
BALL_RADIUS     equ 20          ; Pixels (40px diameter)
BALL_START_X    equ 80          ; Center of screen
BALL_GROUND_Y   equ 124         ; Y at floor level
BOUNCE_HEIGHT   equ 55          ; Max bounce above ground

; --- Grid layout (halved X from CGA version) ---
GRID_LEFT       equ 31          ; Wall left edge
GRID_RIGHT      equ 128         ; Wall right edge (original)
GRID_LAST_V     equ GRID_LEFT + 15 * WALL_COL_SP ; 121: last vertical line
WALL_COL_SP     equ 6           ; Column spacing
WALL_ROW_SP     equ 11          ; Row spacing (same vertical)
WALL_BOTTOM     equ 165         ; 15 rows * 11px
FLOOR_DEPTH     equ 25          ; Floor extends 25px below wall
FLOOR_LEFT      equ 4           ; Floor widens
FLOOR_RIGHT     equ 154
FLOOR_COL_SP    equ 10          ; Floor column spacing

; ============================================
; Entry Point
; ============================================
start:
    ; DOS COM starts with CS=DS=PSP segment; make the requirement explicit.
    push cs
    pop ds
    cld
    ; Do not read the command-tail text when its length byte is zero.
    cmp byte [0x0080], 0
    je .no_command_tail
    mov al, [0x0081]
.no_command_tail:
    ; Save the BIOS mode so exit restores the caller's display mode.
    mov ah, 0x0F
    int 0x10
    mov [orig_video_mode], al

    ; Set BIOS mode 4 first (initializes CRTC timing)
    mov ax, 0x0004
    int 0x10

    ; ACV-1030: 8-bit bus, no 64KB page mode.
    mov dx, PORT_REG_ADDR
    mov al, 0x67
    out dx, al                  ; V6355 register/palette address
    mov dx, PORT_REG_DATA
    mov al, 0x18
    out dx, al                  ; V6355 register/palette data

    ; ACV-1030: 200 lines, NTSC, color, CRT.
    mov dx, PORT_REG_ADDR
    mov al, 0x65
    out dx, al                  ; V6355 register/palette address
    mov dx, PORT_REG_DATA
    mov al, 0x01
    out dx, al                  ; V6355 register/palette data

    ; Close register/palette state before the hidden-mode unlock.
    mov dx, PORT_REG_ADDR
    mov al, 0x80
    out dx, al                  ; V6355 register/palette address

    ; Unlock 16-color hidden mode.
    mov dx, PORT_MODE
    mov al, 0x4A
    out dx, al                  ; V6355 mode control
    mov dx, PORT_COLOR
    xor al, al
    out dx, al                  ; V6355 color select: black border

    ; Set palette
    call set_palette

    ; Allocate two 16KB off-screen buffers past our code
    mov ax, cs
    add ax, 0x0200
    mov [buffer_seg], ax        ; Back buffer
    add ax, 0x0400
    mov [grid_seg], ax          ; Pre-rendered grid

    ; Draw the grid once into grid_seg
    call prerender_grid

    ; Set initial state
    mov word [ball_x], BALL_START_X
    mov word [ball_y], BALL_GROUND_Y - BOUNCE_HEIGHT
    mov word [ball_dx], 3
    mov word [frame], 0
    mov word [rotation], 0

; ============================================
; Main Loop
; ============================================
main_loop:
    ; Restore background: grid or black depending on toggle
    cmp byte [trail_on], 0
    jne .skip_restore           ; Trail mode — don't erase
    cmp byte [grid_on], 0
    je .clear_black
    call restore_grid           ; Copy grid to back buffer
    jmp .bg_done
.clear_black:
    call clear_buffer           ; Clear back buffer to black
.bg_done:
.skip_restore:
    call calculate_bounce       ; Update ball Y from bounce table
    call draw_ball              ; Render sphere-mapped ball
    cmp byte [vsync_on], 0
    je .no_vsync
    call wait_vsync             ; Sync to vertical retrace
.no_vsync:
    call flip_buffer            ; Copy back buffer to VRAM

    ; Advance animation state
    inc word [frame]
    add word [rotation], 4

    ; Move ball horizontally
    mov ax, [ball_x]
    add ax, [ball_dx]
    mov [ball_x], ax

    ; Bounce off walls
    cmp ax, BALL_RADIUS + 10
    jg .no_left
    mov word [ball_dx], 3
    call play_boing
.no_left:
    mov ax, [ball_x]
    cmp ax, SCREEN_WIDTH - BALL_RADIUS - 10
    jl .no_right
    mov word [ball_dx], -3
    call play_boing
.no_right:

    ; Check for keys
    mov ah, 1
    int 0x16
    jz main_loop
    mov ah, 0
    int 0x16
    cmp al, 27              ; ESC = quit
    je .do_exit
    cmp al, ' '             ; SPACE = toggle grid
    jne .not_space
    xor byte [grid_on], 1
    jmp main_loop
.not_space:
    or al, 0x20            ; Lowercase
    cmp al, 's'             ; S = toggle vsync
    jne .not_s
    xor byte [vsync_on], 1
    jmp main_loop
.not_s:
    cmp al, 'd'             ; D = toggle trail
    jne main_loop
    xor byte [trail_on], 1
    jmp main_loop
.do_exit:

    ; Silence speaker and exit
    in al, 0x61
    and al, 0xFC
    out 0x61, al
    call restore_cga_palette
    call disable_graphics_mode
    xor ah, ah
    mov al, [orig_video_mode]
    int 0x10
    mov ax, 0x4C00
    int 0x21

; ============================================
; Set Palette — Write 16 colors to V6355D DAC
; ============================================
set_palette:
    push ax
    push cx
    push dx
    push si

    cli
    mov dx, PORT_REG_ADDR
    mov al, 0x40                ; Open palette write at color 0
    out dx, al                  ; V6355 register/palette address
    jmp short $+2

    mov dx, PORT_REG_DATA
    mov si, palette_data
    mov cx, 32                  ; 16 colors × 2 bytes
.pal_loop:
    lodsb
    out dx, al                  ; V6355 register/palette data
    jmp short $+2
    loop .pal_loop

    mov dx, PORT_REG_ADDR
    mov al, 0x80                ; Close palette write
    out dx, al                  ; V6355 register/palette address
    sti

    pop si
    pop dx
    pop cx
    pop ax
    ret

; ============================================
; Put Pixel into buffer (ES must point to buffer)
; Input: SI = x (0-159), DI = y (0-199), CL = color (0-15)
; ============================================
put_pixel:
    push ax
    push bx

    ; Byte offset: (y/2)*80 + x/2, odd rows at +2000h
    mov ax, di
    shr ax, 1
    mov bx, ax
    shl bx, 6                  ; *64
    shl ax, 4                  ; *16
    add bx, ax                 ; = *80
    test di, 1
    jz .even_row
    add bx, ODD_BANK
.even_row:
    mov ax, si
    shr ax, 1
    add bx, ax

    test si, 1
    jnz .right_pixel

    ; Left pixel = high nibble
    mov al, [es:bx]
    and al, 0x0F
    mov ah, cl
    shl ah, 4
    or al, ah
    mov [es:bx], al
    jmp .pp_done

.right_pixel:
    ; Right pixel = low nibble
    mov al, [es:bx]
    and al, 0xF0
    or al, cl
    mov [es:bx], al

.pp_done:
    pop bx
    pop ax
    ret

; ============================================
; Calculate Ball Y from Bounce Table
; ============================================
calculate_bounce:
    push ax
    push bx

    mov bx, [frame]
    shl bx, 1
    and bx, 0x7E
    mov ax, [bounce_table + bx]

    mov bx, BOUNCE_HEIGHT
    mul bx
    mov al, ah
    xor ah, ah

    mov bx, BALL_GROUND_Y
    sub bx, ax
    mov [ball_y], bx

    mov bx, [frame]
    and bx, 0x1F
    cmp bx, 0
    jne .no_boing
    call play_boing
.no_boing:
    pop bx
    pop ax
    ret

; ============================================
; Draw Ball — Optimized Sphere-Mapped Checkerboard
;
; Two key optimizations over naive per-pixel approach:
; 1) Incremental rotation: instead of 2×IMUL per pixel,
;    step rx/ry by constant deltas (+237, -96) across
;    the scanline. Only 2 IMULs per ROW for init.
; 2) Compute-once / write-twice: checker colors are
;    computed into a small scanline buffer, then replayed
;    to both screen rows (aspect-ratio doubling).
; Net: ~80 IMULs/frame instead of ~6400.
; ============================================
draw_ball:
    pusha
    push es

    mov ax, [buffer_seg]
    mov es, ax

    mov word [ball_iy], -BALL_RADIUS

.y_loop:
    ; Get circle half-width for this row
    mov bx, [ball_iy]
    test bx, bx
    jns .iy_pos
    neg bx
.iy_pos:
    cmp bx, BALL_RADIUS
    jg .next_y
    xor bh, bh
    mov al, [span_half + bx]
    test al, al
    jz .next_y
    xor ah, ah
    mov [span_w], ax

    ; Pre-compute tilt rotation components for this row
    ; 22° tilt: cos≈237/256, sin≈96/256
    imul ax, [ball_iy], 237
    mov [iy_cos], ax
    imul ax, [ball_iy], 96
    mov [iy_sin], ax

    ; Compute visible X range, clipped to screen
    mov ax, [ball_x]
    mov bx, ax
    sub ax, [span_w]
    add bx, [span_w]
    cmp ax, 0
    jge .l_ok
    xor ax, ax
.l_ok:
    cmp bx, SCREEN_WIDTH - 1
    jle .r_ok
    mov bx, SCREEN_WIDTH - 1
.r_ok:
    cmp ax, bx
    jg .next_y
    mov [scan_left], ax
    mov [scan_right], bx

    ; === Initialize incremental rotation accumulators ===
    ; ix_start = byte-aligned scan_left - ball_x
    mov ax, [scan_left]
    and ax, 0xFFFE              ; Align to byte boundary
    sub ax, [ball_x]            ; ix_start (signed)
    ; rx_acc = ix_start * cos + iy * sin
    imul cx, ax, 237
    add cx, [iy_sin]
    mov [rx_acc], cx
    ; ry_acc = ix_start * (-sin) + iy * cos
    imul cx, ax, -96
    add cx, [iy_cos]
    mov [ry_acc], cx

    ; === Compute scanline into buffer (once per sphere row) ===
    mov ax, [scan_left]
    and ax, 0xFFFE
    mov si, ax                  ; SI = current screen x
    xor bx, bx                 ; BX = buffer byte offset (replaces buf_count)

.compute_loop:
    cmp si, [scan_right]
    jg .compute_done

    ; DH = acc_byte, DL = acc_mask (kept in registers)
    xor dh, dh                 ; acc_byte = 0
    mov dl, 0xFF               ; acc_mask = 0xFF

    ; Pixel 0 — left pixel (high nibble)
    mov ax, si
    cmp ax, [scan_left]
    jl .cskip_p0
    cmp ax, [scan_right]
    jg .cskip_p0
    push bx                     ; Save buffer pointer
    push dx                     ; Save acc_byte/acc_mask
    call .get_checker_inc
    pop dx
    pop bx
    shl al, 4
    or dh, al
    and dl, 0x0F
.cskip_p0:
    ; Step rotation to next pixel
    add word [rx_acc], 237
    sub word [ry_acc], 96

    ; Pixel 1 — right pixel (low nibble)
    lea ax, [si+1]
    cmp ax, [scan_left]
    jl .cskip_p1
    cmp ax, [scan_right]
    jg .cskip_p1
    push bx                     ; Save buffer pointer
    push dx                     ; Save acc_byte/acc_mask
    call .get_checker_inc
    pop dx
    pop bx
    or dh, al
    and dl, 0xF0
.cskip_p1:
    ; Step rotation to next pixel
    add word [rx_acc], 237
    sub word [ry_acc], 96

    ; Save packed byte + mask to scanline buffer
    mov [scanline_buf + bx], dh
    mov [scanline_buf + bx + 1], dl
    add bx, 2

    add si, 2
    jmp .compute_loop

.compute_done:
    shr bx, 1
    mov [buf_count], bx         ; Store final count for replay loops
    ; === Replay buffer to both screen rows (aspect ratio) ===
    mov word [row_pass], 0

.row_write_loop:
    ; Screen Y = ball_y + ball_iy * 2 + row_pass
    mov di, [ball_iy]
    sal di, 1
    add di, [ball_y]
    add di, [row_pass]

    cmp di, 0
    jl .skip_row
    cmp di, SCREEN_HEIGHT
    jge .skip_row

    ; Compute row offset: (y/2)*80, odd rows at +2000h
    mov ax, di
    shr ax, 1
    mov bx, ax
    shl bx, 6
    shl ax, 4
    add bx, ax
    test di, 1
    jz .row_even
    add bx, ODD_BANK
.row_even:
    ; BX = row_base (kept in register)

    ; Replay scanline_buf to this screen row
    mov ax, [scan_left]
    and ax, 0xFFFE
    shr ax, 1
    add bx, ax                 ; BX = row_base + starting byte offset
    mov dx, [buf_count]        ; DX = loop limit (in registers)
    xor cx, cx                 ; CX = buffer index
    mov si, cx                 ; SI = buffer byte offset (cx*2)

.replay_loop:
    cmp cx, dx
    jge .skip_row

    ; Load saved byte and mask from buffer
    mov al, [scanline_buf + si]     ; acc_byte
    mov ah, [scanline_buf + si + 1] ; acc_mask

    cmp ah, 0xFF
    je .replay_next             ; No ball pixels — skip

    mov di, bx                  ; DI = VRAM byte offset

    cmp ah, 0
    jne .replay_partial
    mov [es:di], al             ; Both pixels — direct write
    jmp .replay_next
.replay_partial:
    mov ch, [es:di]             ; Read-modify-write
    and ch, ah
    or  ch, al
    mov [es:di], ch
    xor ch, ch                  ; Restore CX high byte

.replay_next:
    inc cx
    add si, 2                   ; Advance buffer pointer
    inc bx                      ; Advance VRAM byte offset
    jmp .replay_loop

.skip_row:
    inc word [row_pass]
    cmp word [row_pass], 2
    jl .row_write_loop

.next_y:
    inc word [ball_iy]
    cmp word [ball_iy], BALL_RADIUS + 1
    jl .y_loop

    pop es
    popa
    ret

; --- Checker color from incremental rotation ---
; Uses rx_acc/ry_acc instead of per-pixel IMUL.
; Output: AL = COLOR_RED (2) or COLOR_WHITE (3)
; rot_span kept in DX register through latitude section to avoid
; memory round-trip. rot_lat stays in memory (MUL clobbers DX).
.get_checker_inc:
    mov cx, [rx_acc]
    sar cx, 8                   ; rx
    mov dx, [ry_acc]
    sar dx, 8                   ; ry
    push cx

    ; --- Latitude from ry ---
    mov ax, dx
    mov cx, ax
    test ax, ax
    jns .ry_pos
    neg ax
.ry_pos:
    cmp ax, BALL_RADIUS
    jle .ry_ok
    mov ax, BALL_RADIUS
.ry_ok:
    mov bx, ax

    xor ah, ah
    mov al, [span_half + bx]
    mov dx, ax                  ; DX = rot_span (register)

    mov al, [sphere_angle + bx]
    test cx, cx
    jns .lat_pos
    neg ax
.lat_pos:
    sar ax, 5
    mov [rot_lat], ax

    ; --- Longitude from rx ---
    pop ax
    mov cx, ax
    test ax, ax
    jns .rx_pos
    neg ax
.rx_pos:
    cmp ax, BALL_RADIUS
    jle .rx_ok
    mov ax, BALL_RADIUS
.rx_ok:
    test dx, dx                 ; rot_span in DX
    jz .edge
    mov bx, dx                  ; BX = rot_span
    shl bx, 1
    mul word [recip_R + bx]
    mov al, ah
    mov ah, dl
    cmp ax, BALL_RADIUS
    jle .norm_ok
    mov ax, BALL_RADIUS
.norm_ok:
    mov bx, ax
    xor ah, ah
    mov al, [sphere_angle + bx]
    test cx, cx
    jns .lon_pos
    neg ax
.lon_pos:
    add ax, [rotation]
    sar ax, 5
    add ax, [rot_lat]
    and al, 1
    add al, COLOR_RED           ; 0→red, 1→white
    ret

.edge:
    mov al, COLOR_RED
    ret

; --- draw_ball working variables ---
ball_iy:    dw 0
span_w:     dw 0
row_base:   dw 0
iy_cos:     dw 0
iy_sin:     dw 0
rot_span:   dw 0
rot_lat:    dw 0
scan_left:  dw 0
scan_right: dw 0
byte_off:   dw 0
acc_byte:   db 0
acc_mask:   db 0
row_pass:   dw 0
rx_acc:     dw 0
ry_acc:     dw 0
buf_count:  dw 0
scanline_buf: times 40 db 0   ; 20 byte positions × 2 (byte+mask)

; ============================================
; Prerender Grid (called once at startup)
; ============================================
prerender_grid:
    pusha
    push es

    ; Clear grid buffer to black
    mov ax, [grid_seg]
    mov es, ax
    xor di, di
    xor ax, ax
    mov cx, 4000
    rep stosw
    mov di, ODD_BANK
    mov cx, 4000
    rep stosw

    ; --- Back wall: vertical lines ---
    mov word [g_idx], 0
.wall_v_loop:
    cmp word [g_idx], 16
    jge .wall_h_start
    mov ax, [g_idx]
    imul ax, ax, WALL_COL_SP
    add ax, GRID_LEFT
    cmp ax, GRID_RIGHT + 1
    jg .wall_v_done
    mov [g_x], ax
    mov di, 0
.wall_v_y:
    cmp di, WALL_BOTTOM
    jg .wall_v_next
    mov si, [g_x]
    mov cl, COLOR_GRID
    call put_pixel
    inc di
    jmp .wall_v_y
.wall_v_next:
    inc word [g_idx]
    jmp .wall_v_loop
.wall_v_done:

.wall_h_start:
    ; --- Back wall: horizontal lines ---
    mov word [g_idx], 0
.wall_h_loop:
    cmp word [g_idx], 16
    jge .floor_vlines
    mov ax, [g_idx]
    imul ax, ax, WALL_ROW_SP
    mov di, ax
    mov si, GRID_LEFT
.wall_h_x:
    cmp si, GRID_LAST_V + 1
    jge .wall_h_next
    mov cl, COLOR_GRID
    call put_pixel
    inc si
    jmp .wall_h_x
.wall_h_next:
    inc word [g_idx]
    jmp .wall_h_loop

.floor_vlines:
    ; --- Floor: vertical lines fanning out ---
    mov word [g_idx], 0
.fv_col_loop:
    cmp word [g_idx], 16
    jge .floor_hlines

    mov ax, [g_idx]
    imul ax, ax, WALL_COL_SP
    add ax, GRID_LEFT
    cmp ax, GRID_RIGHT + 1
    jg .fv_col_done
    mov [g_x], ax

    mov ax, [g_idx]
    imul ax, ax, FLOOR_COL_SP
    add ax, FLOOR_LEFT
    mov [g_base], ax

    mov di, WALL_BOTTOM + 1
.fv_y_loop:
    cmp di, 191
    jge .fv_col_next
    mov ax, di
    sub ax, WALL_BOTTOM
    mov bx, [g_base]
    sub bx, [g_x]
    imul bx
    mov bx, FLOOR_DEPTH
    idiv bx
    add ax, [g_x]
    cmp ax, 0
    jl .fv_y_skip
    cmp ax, SCREEN_WIDTH - 1
    jg .fv_y_skip
    mov si, ax
    mov cl, COLOR_GRID
    call put_pixel
.fv_y_skip:
    inc di
    jmp .fv_y_loop
.fv_col_next:
    inc word [g_idx]
    jmp .fv_col_loop
.fv_col_done:

.floor_hlines:
    ; --- Floor: 3 horizontal lines ---
    mov word [g_idx], 0
.fh_loop:
    cmp word [g_idx], 3
    jge .grid_done

    mov bx, [g_idx]
    shl bx, 1
    mov di, [floor_ytab + bx]

    mov ax, di
    sub ax, WALL_BOTTOM
    mov bx, FLOOR_LEFT - GRID_LEFT
    imul bx
    mov bx, FLOOR_DEPTH
    idiv bx
    add ax, GRID_LEFT
    mov [g_base], ax

    mov ax, di
    sub ax, WALL_BOTTOM
    mov bx, FLOOR_RIGHT - GRID_LAST_V
    imul bx
    mov bx, FLOOR_DEPTH
    idiv bx
    add ax, GRID_LAST_V
    mov [g_right], ax

    mov si, [g_base]
.fh_x_loop:
    cmp si, [g_right]
    jg .fh_next
    cmp si, 0
    jl .fh_skip
    cmp si, SCREEN_WIDTH - 1
    jg .fh_next
    mov cl, COLOR_GRID
    call put_pixel
.fh_skip:
    inc si
    jmp .fh_x_loop
.fh_next:
    inc word [g_idx]
    jmp .fh_loop

.grid_done:
    pop es
    popa
    ret

; --- Grid working variables ---
floor_ytab: dw 171, 180, 190
g_x:        dw 0
g_idx:      dw 0
g_base:     dw 0
g_right:    dw 0

; ============================================
; Clear Buffer — Fill back buffer with black
; ============================================
clear_buffer:
    pusha
    push es

    mov ax, [buffer_seg]
    mov es, ax
    xor di, di
    xor ax, ax
    mov cx, 4000
    rep stosw
    mov di, ODD_BANK
    mov cx, 4000
    rep stosw

    pop es
    popa
    ret

; ============================================
; Restore Grid — Copy prerendered grid to back buffer
; ============================================
restore_grid:
    pusha
    push ds
    push es

    mov ax, [grid_seg]
    mov ds, ax
    mov ax, [cs:buffer_seg]
    mov es, ax

    xor si, si
    xor di, di
    mov cx, 4000
    rep movsw

    mov si, ODD_BANK
    mov di, ODD_BANK
    mov cx, 4000
    rep movsw

    pop es
    pop ds
    popa
    ret

; ============================================
; Flip Buffer — Copy back buffer to VRAM at B000h
; ============================================
flip_buffer:
    pusha
    push ds
    push es

    mov ax, [buffer_seg]
    mov ds, ax
    mov ax, VRAM_SEGMENT
    mov es, ax

    xor si, si
    xor di, di
    mov cx, 4000
    rep movsw

    mov si, ODD_BANK
    mov di, ODD_BANK
    mov cx, 4000
    rep movsw

    pop es
    pop ds
    popa
    ret

; ============================================
; Wait for Vertical Retrace (bit 3 of port 3DAh)
; ============================================
wait_vsync:
    push ax
    push dx
    mov dx, 0x3DA               ; V6355 status register
.w1: in al, dx
    test al, 8
    jnz .w1
.w2: in al, dx
    test al, 8
    jz .w2
    pop dx
    pop ax
    ret

; ============================================
; Play Boing — Rising-pitch chirp via PC speaker
; ============================================
play_boing:
    push ax
    push bx
    push cx
    push dx

    mov al, 0xB6
    out 0x43, al

    mov ax, 2386
    out 0x42, al
    mov al, ah
    out 0x42, al

    in al, 0x61
    or al, 0x03
    out 0x61, al

    mov bx, 2386
.boing_loop:
    mov ax, bx
    out 0x42, al
    mov al, ah
    out 0x42, al
    mov cx, 500
.delay: loop .delay
    add bx, 200
    cmp bx, 8000
    jl .boing_loop

    in al, 0x61
    and al, 0xFC
    out 0x61, al

    pop dx
    pop cx
    pop bx
    pop ax
    ret

; ============================================
; Restore CGA Default Palette
; ============================================
restore_cga_palette:
    push ax
    push cx
    push dx
    push si

    cli
    mov dx, PORT_REG_ADDR
    mov al, 0x40                ; Open palette write at color 0
    out dx, al                  ; V6355 register/palette address
    jmp short $+2

    mov dx, PORT_REG_DATA
    mov si, cga_default_palette
    mov cx, 32                  ; 16 colors × 2 bytes
.cga_pal_loop:
    lodsb
    out dx, al                  ; V6355 register/palette data
    jmp short $+2
    loop .cga_pal_loop

    mov dx, PORT_REG_ADDR
    mov al, 0x80                ; Close palette write
    out dx, al                  ; V6355 register/palette address
    sti

    pop si
    pop dx
    pop cx
    pop ax
    ret

; ============================================
; Disable Hidden Graphics Mode
; ============================================
disable_graphics_mode:
    push ax
    push dx

    ; Reset register 0x65 (Monitor Control)
    mov dx, PORT_REG_ADDR
    mov al, 0x65
    out dx, al                  ; V6355 register/palette address
    jmp short $+2
    mov dx, PORT_REG_DATA
    mov al, 0x09                ; 200 lines, standard CGA
    out dx, al                  ; V6355 register/palette data
    jmp short $+2

    ; Reset mode register to standard CGA
    mov dx, PORT_MODE
    mov al, 0x28
    out dx, al                  ; V6355 mode control

    pop dx
    pop ax
    ret

; ============================================
; Data Section
; ============================================

buffer_seg: dw 0
grid_seg:   dw 0
orig_video_mode: db 0

ball_x:     dw BALL_START_X
ball_y:     dw BALL_GROUND_Y
ball_dx:    dw 3
frame:      dw 0
rotation:   dw 0
grid_on:    db 1             ; 1 = show grid, 0 = no grid
vsync_on:   db 1             ; 1 = vsync enabled, 0 = free-running
trail_on:   db 0             ; 0 = clear each frame, 1 = leave trail

; --- Palette data (16 colors × 2 bytes) ---
; Format: byte1 = [-----RRR], byte2 = [0GGG0BBB]
palette_data:
    db 0x00, 0x00       ; 0: Black (background)
    db 0x03, 0x07       ; 1: Grid — purple/blue (R=3, G=0, B=7)
    db 0x07, 0x00       ; 2: Red checkers (R=7, G=0, B=0)
    db 0x07, 0x77       ; 3: White checkers (R=7, G=7, B=7)
    db 0x00, 0x00       ; 4-15: unused (black)
    db 0x00, 0x00
    db 0x00, 0x00
    db 0x00, 0x00
    db 0x00, 0x00
    db 0x00, 0x00
    db 0x00, 0x00
    db 0x00, 0x00
    db 0x00, 0x00
    db 0x00, 0x00
    db 0x00, 0x00
    db 0x00, 0x00

; --- CGA default palette for exit ---
cga_default_palette:
    db 0x00, 0x00       ; 0:  Black
    db 0x00, 0x05       ; 1:  Blue
    db 0x00, 0x50       ; 2:  Green
    db 0x00, 0x55       ; 3:  Cyan
    db 0x05, 0x00       ; 4:  Red
    db 0x05, 0x05       ; 5:  Magenta
    db 0x05, 0x20       ; 6:  Brown
    db 0x05, 0x55       ; 7:  Light Gray
    db 0x02, 0x22       ; 8:  Dark Gray
    db 0x02, 0x27       ; 9:  Light Blue
    db 0x02, 0x72       ; 10: Light Green
    db 0x02, 0x77       ; 11: Light Cyan
    db 0x07, 0x22       ; 12: Light Red
    db 0x07, 0x27       ; 13: Light Magenta
    db 0x07, 0x70       ; 14: Yellow
    db 0x07, 0x77       ; 15: White

; --- Bounce table (64 entries, half-sine arc 0..255..0) ---
bounce_table:
    dw 0, 13, 25, 37, 50, 62, 74, 86
    dw 98, 109, 120, 131, 142, 152, 162, 171
    dw 180, 189, 197, 205, 212, 219, 225, 231
    dw 236, 240, 244, 247, 250, 252, 254, 255
    dw 255, 255, 254, 252, 250, 247, 244, 240
    dw 236, 231, 225, 219, 212, 205, 197, 189
    dw 180, 171, 162, 152, 142, 131, 120, 109
    dw 98, 86, 74, 62, 50, 37, 25, 13

; --- Sphere-mapping lookup tables (R=20) ---

; sphere_angle[x] = asin(x/R) * 128 / (pi/2)
sphere_angle:
    db 0, 4, 8, 12, 17, 21, 26, 31, 36, 42
    db 47, 54, 60, 69, 78, 86, 95, 102, 109, 118
    db 128

; span_half[iy] = floor(sqrt(R^2 - iy^2))
span_half:
    db 20, 19, 19, 19, 19, 19, 18, 18, 17, 17
    db 16, 16, 15, 14, 14, 13, 12, 10, 9, 6
    db 0

; recip_R[s] = round(R * 256 / s)
recip_R:
    dw 0                        ; s=0 (unused)
    dw 5120, 2560, 1707, 1280, 1024, 853, 731, 640
    dw 569, 512, 465, 427, 394, 366, 341, 320
    dw 301, 284, 269, 256
