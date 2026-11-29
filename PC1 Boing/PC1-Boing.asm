; ============================================
; Amiga Boing Ball Demo — Olivetti PC1 (Direct Port)
; By Retro Erik, 2026
;
; Defaults to cached checkerboard phases. /R = live, /E = 86Box.
;
; Controls: ESC = quit, SPACE = grid on/off,
;           S = vsync on/off, D = trail on/off
;
; Assemble: nasm -f bin PC1-Boing.asm -o PC1BOING.COM
; ============================================

[BITS 16]
CPU 186
[ORG 0x0100]

; --- Screen geometry ---
SCREEN_WIDTH    equ 160
SCREEN_HEIGHT   equ 200
VRAM_SEGMENT    equ 0xB000
BOX_VRAM_SEGMENT equ 0xB800     ; Standalone V6355D in patched 86Box
ODD_BANK        equ 0x2000      ; Odd scanline bank offset
BYTES_PER_ROW   equ 80          ; 160 pixels / 2 pixels per byte
BUFFER_BYTES    equ 0x4000
STACK_RESERVE   equ 1024

; --- Palette indices ---
COLOR_BG        equ 0           ; Black background
COLOR_GRID      equ 1           ; Grid lines (purple/blue)
COLOR_RED       equ 2           ; Red checkers
COLOR_WHITE     equ 3           ; White checkers

; --- Ball parameters (halved for 160-wide screen) ---
BALL_RADIUS     equ 20          ; Pixels (40px diameter)
BALL_START_X    equ 80          ; Center of screen
BALL_ROWS       equ 2 * BALL_RADIUS - 1 ; Before vertical doubling
BALL_TOP        equ 2 * (BALL_RADIUS - 1)
BALL_GROUND_Y   equ WALL_BOTTOM - (BALL_TOP + 1)
BOUNCE_HEIGHT   equ BALL_GROUND_Y - 69 ; Preserve the original apex
ROTATION_STEP   equ 4
ROTATION_PERIOD equ 64
CACHE_ROW_BYTES equ BALL_RADIUS + 1
CACHE_FRAME_BYTES equ BALL_ROWS * CACHE_ROW_BYTES
CACHE_ALIGN_BYTES equ (ROTATION_PERIOD / ROTATION_STEP) * CACHE_FRAME_BYTES
CACHE_BYTES     equ 2 * CACHE_ALIGN_BYTES

PORT_CGA_STATUS equ 0x3DA
PORT_PIT_MODE   equ 0x43
PORT_PIT_CLOCK  equ 0x40
PORT_PIT_TONE   equ 0x42
PORT_SPEAKER    equ 0x61
BOING_STEP      equ 8000        ; Channel 0 counts (~3.4 ms in BIOS mode 3)

; --- Grid layout (halved X from CGA version) ---
GRID_LEFT       equ 19          ; Two extra wall lines on each side
GRID_LINES      equ 20
GRID_LAST_V     equ GRID_LEFT + (GRID_LINES - 1) * WALL_COL_SP
WALL_COL_SP     equ 6           ; Column spacing
WALL_ROW_SP     equ 11          ; Row spacing (same vertical)
WALL_BOTTOM     equ 165         ; 15 rows * 11px
FLOOR_DEPTH     equ 25          ; Floor extends 25px below wall
FLOOR_LEFT      equ 3           ; Floor widens
FLOOR_COL_SP    equ 8           ; Floor column spacing
FLOOR_RIGHT     equ FLOOR_LEFT + (GRID_LINES - 1) * FLOOR_COL_SP
BALL_LEFT_LIMIT equ GRID_LEFT + BALL_RADIUS
BALL_RIGHT_LIMIT equ GRID_LAST_V - BALL_RADIUS

; ============================================
; Entry Point
; ============================================
start:
    cld
    call parse_command
    mov ax, BUFFER_OFFSET + 2 * BUFFER_BYTES + STACK_RESERVE
    cmp byte [realtime], 0
    jne .check_memory
    add ax, CACHE_BYTES
.check_memory:
    cmp sp, ax
    jae .memory_ok
    mov dx, no_memory
    jmp startup_error
.memory_ok:
    mov ax, cs
    add ax, BUFFER_OFFSET / 16
    mov [buffer_seg], ax
    add ax, BUFFER_BYTES / 16
    mov [grid_seg], ax
    add ax, BUFFER_BYTES / 16
    mov [cache_seg], ax
    cmp byte [realtime], 0
    jne .grid
    call build_ball_cache
.grid:
    call prerender_grid
    mov ah, 0x0F
    int 0x10
    and al, 0x7F
    mov [orig_video_mode], al

    ; Set BIOS mode 4 first (initializes CRTC timing)
    mov ax, 0x0004
    int 0x10

    ; Unlock 16-color hidden mode
    mov dx, 0x3D8
    mov al, 0x4A
    out dx, al
    inc dx                      ; DX = 0x3D9
    xor al, al
    out dx, al                  ; Black border

    ; Set palette
    call set_palette

    ; Set initial state
    mov word [ball_x], BALL_START_X
    mov word [rotation], 0

; ============================================
; Main Loop
; ============================================
main_loop:
    call calculate_bounce
    call find_dirty_rect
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
    cmp byte [realtime], 0
    jne .live
    call draw_cached_ball
    jmp .drawn
.live:
    call draw_ball              ; Render sphere-mapped ball
.drawn:
    cmp byte [vsync_on], 0
    je .no_vsync
    call wait_vsync             ; Sync to vertical retrace
.no_vsync:
    call flip_buffer            ; Publish the changed region

    ; React to the position just displayed.
    mov ax, [ball_x]
    cmp ax, BALL_LEFT_LIMIT
    jg .no_left
    mov word [ball_dx], 3
    jmp .boing
.no_left:
    cmp ax, BALL_RIGHT_LIMIT
    jl .check_floor
    mov word [ball_dx], -3
    jmp .boing
.check_floor:
    cmp word [ball_y], BALL_GROUND_Y
    jne .advance
.boing:
    call play_boing
.advance:
    inc word [frame]
    add word [rotation], ROTATION_STEP
    add ax, [ball_dx]
.clamp_left:
    cmp ax, BALL_LEFT_LIMIT
    jge .clamp_right
    mov ax, BALL_LEFT_LIMIT
.clamp_right:
    cmp ax, BALL_RIGHT_LIMIT
    jle .position_ready
    mov ax, BALL_RIGHT_LIMIT
.position_ready:
    mov [ball_x], ax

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
    cmp byte [trail_on], 0
    jne main_loop
    mov byte [full_refresh], 1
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
    jnz main_loop
    mov byte [full_refresh], 1
    jmp main_loop
.do_exit:

    ; Silence speaker and exit
    call silence_speaker
    call restore_cga_palette
    call disable_graphics_mode
    xor ah, ah
    mov al, [orig_video_mode]
    int 0x10
    mov ax, 0x4C00
    int 0x21

parse_command:
    mov si, 0x81
    xor cx, cx
    mov cl, [si-1]
.next:
    call skip_spaces
    jcxz .done
    cmp cx, 2
    jb .usage
    lodsb
    cmp al, '/'
    jne .usage
    lodsb
    or al, 0x20
    cmp al, 'r'
    jne .check_emulator
    mov byte [realtime], 1
    jmp .delimiter
.check_emulator:
    cmp al, 'e'
    jne .usage
    mov word [video_segment], BOX_VRAM_SEGMENT
.delimiter:
    sub cx, 2
    jcxz .done
    cmp byte [si], ' '
    je .next
    cmp byte [si], 9
    je .next
.usage:
    mov dx, usage
    jmp startup_error
.done:
    ret

skip_spaces:
    jcxz .done
    cmp byte [si], ' '
    je .skip
    cmp byte [si], 9
    jne .done
.skip:
    inc si
    loop skip_spaces
.done:
    ret

startup_error:
    mov ah, 0x09
    int 0x21
    mov ax, 0x4C01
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
    mov dx, 0x3DD
    mov al, 0x40                ; Open palette write at color 0
    out dx, al
    jmp short $+2

    inc dx                      ; DX = 0x3DE
    mov si, palette_data
    mov cx, 32                  ; 16 colors × 2 bytes
.pal_loop:
    lodsb
    out dx, al
    jmp short $+2
    loop .pal_loop

    dec dx                      ; DX = 0x3DD
    mov al, 0x80                ; Close palette write
    out dx, al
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
    call service_boing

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

    ; Use the one-operand form: immediate IMUL miscalculates on 86Box's V20.
    mov ax, [ball_iy]
    imul word [tilt_cos]
    mov [iy_cos], ax
    mov ax, [ball_iy]
    imul word [tilt_sin]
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
    mov cx, ax
    imul word [tilt_cos]
    add ax, [iy_sin]
    mov [rx_acc], ax
    ; ry_acc = ix_start * (-sin) + iy * cos
    mov ax, cx
    imul word [tilt_sin]
    neg ax
    add ax, [iy_cos]
    mov [ry_acc], ax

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
scanline_buf: times 2 * CACHE_ROW_BYTES db 0 ; Packed bytes and their masks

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
    cmp word [g_idx], GRID_LINES
    jge .wall_h_start
    mov ax, [g_idx]
    mul word [wall_col_spacing]
    add ax, GRID_LEFT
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
.wall_h_start:
    ; --- Back wall: horizontal lines ---
    mov word [g_idx], 0
.wall_h_loop:
    cmp word [g_idx], 16
    jge .floor_vlines
    mov ax, [g_idx]
    mul word [wall_row_spacing]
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
    cmp word [g_idx], GRID_LINES
    jge .floor_hlines

    mov ax, [g_idx]
    mul word [wall_col_spacing]
    add ax, GRID_LEFT
    mov [g_x], ax

    mov ax, [g_idx]
    mul word [floor_col_spacing]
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
wall_col_spacing: dw WALL_COL_SP
wall_row_spacing: dw WALL_ROW_SP
floor_col_spacing: dw FLOOR_COL_SP

; ============================================
; Find the byte-aligned rectangle covering the previous and current ball.
; ============================================
find_dirty_rect:
    mov ax, [ball_x]
    mov bx, [prev_x]
    mov [prev_x], ax
    cmp ax, bx
    jbe .x_sorted
    xchg ax, bx
.x_sorted:
    sub ax, BALL_RADIUS
    shr ax, 1
    mov [dirty_x], ax
    add bx, BALL_RADIUS
    shr bx, 1
    sub bx, ax
    inc bx
    mov [dirty_width], bx

    mov ax, [ball_y]
    mov bx, [prev_y]
    mov [prev_y], ax
    cmp ax, bx
    jbe .y_sorted
    xchg ax, bx
.y_sorted:
    sub bx, ax
    add bx, 2 * BALL_ROWS
    mov [dirty_height], bx
    sub ax, BALL_TOP
    mov [dirty_y], ax

    cmp byte [full_refresh], 0
    je .done
    mov byte [full_refresh], 0
    mov word [dirty_x], 0
    mov word [dirty_y], 0
    mov word [dirty_width], BYTES_PER_ROW
    mov word [dirty_height], SCREEN_HEIGHT
.done:
    ret

clear_buffer:
    pusha
    push es

    mov es, [buffer_seg]
    xor ax, ax
    call transfer_dirty

    pop es
    popa
    ret

; ============================================
; Restore the affected grid region to the back buffer.
; ============================================
restore_grid:
    pusha
    push ds
    push es

    mov ax, [grid_seg]
    mov ds, ax
    mov ax, [cs:buffer_seg]
    mov es, ax

    call transfer_dirty        ; AX is nonzero for a copy.

    pop es
    pop ds
    popa
    ret

; ============================================
; Copy the affected region from the back buffer to VRAM.
; ============================================
flip_buffer:
    pusha
    push ds
    push es

    mov ax, [buffer_seg]
    mov ds, ax
    mov ax, [cs:video_segment]
    mov es, ax

    call transfer_dirty

    pop es
    pop ds
    popa
    ret

; AX = 0 to clear ES, otherwise copy DS to ES.
transfer_dirty:
    mov bx, [cs:dirty_y]
    shl bx, 1
    mov bx, [cs:screen_rows + bx]
    add bx, [cs:dirty_x]
    mov bp, [cs:dirty_width]
    mov dx, [cs:dirty_height]
.row:
    mov di, bx
    mov cx, bp
    test ax, ax
    jz .clear
    mov si, bx
    shr cx, 1
    rep movsw
    adc cx, cx                 ; Copy the last byte for odd widths.
    rep movsb
    jmp .next
.clear:
    shr cx, 1
    rep stosw
    adc cx, cx
    rep stosb
.next:
    xor bx, ODD_BANK
    test bx, ODD_BANK
    jnz .same_pair
    add bx, BYTES_PER_ROW
.same_pair:
    dec dx
    jnz .row
    ret

; Render each phase once at each pixel alignment. Paired rows are identical,
; so the cache needs only the even-bank copy of each row.
build_ball_cache:
    mov es, [cache_seg]
    xor di, di
    mov word [ball_x], BALL_RADIUS
    mov word [ball_y], BALL_TOP
.alignment:
    call clear_buffer
    mov word [rotation], 0
.phase:
    call draw_ball
    push ds
    mov ds, [buffer_seg]
    xor bx, bx
.row:
    mov si, bx
    mov cx, CACHE_ROW_BYTES
    rep movsb
    add bx, BYTES_PER_ROW
    cmp bx, BYTES_PER_ROW * BALL_ROWS
    jb .row
    pop ds
    add word [rotation], ROTATION_STEP
    cmp word [rotation], ROTATION_PERIOD
    jb .phase
    inc word [ball_x]
    cmp word [ball_x], BALL_RADIUS + 2
    jb .alignment
    ret

draw_cached_ball:
    pusha
    push ds
    push es
    mov es, [buffer_seg]
    mov bx, [rotation]
    and bx, ROTATION_PERIOD - 1
    shr bx, 1
    mov si, [cache_offsets + bx]
    mov ax, [ball_x]
    test al, 1
    jz .aligned
    add si, CACHE_ALIGN_BYTES
.aligned:
    sub ax, BALL_RADIUS
    shr ax, 1
    mov bx, [ball_y]
    sub bx, BALL_TOP
    shl bx, 1
    add ax, [screen_rows + bx]
    mov di, ax
    mov bx, ax
    xor bx, ODD_BANK
    test di, ODD_BANK
    jz .first_even
    add bx, BYTES_PER_ROW
.first_even:
    mov ds, [cache_seg]
    mov bp, BALL_ROWS
.row:
    call service_boing
    mov cx, CACHE_ROW_BYTES
.packed:
    lodsb
    test al, al
    jz .next_byte
    mov ah, al
    and ah, 0x22               ; Both checker colors have this bit set.
    cmp ah, 0x22
    jne .partial
    mov [es:di], al
    mov [es:bx], al
    jmp .next_byte
.partial:
    test al, 0xF0
    mov ah, 0xF0
    jz .merge
    mov ah, 0x0F
.merge:
    mov dl, [es:di]
    and dl, ah
    or dl, al
    mov [es:di], dl
    mov dl, [es:bx]
    and dl, ah
    or dl, al
    mov [es:bx], dl
.next_byte:
    inc di
    inc bx
    loop .packed
    add di, BYTES_PER_ROW - CACHE_ROW_BYTES
    add bx, BYTES_PER_ROW - CACHE_ROW_BYTES
    dec bp
    jnz .row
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
    mov dx, PORT_CGA_STATUS
.w1: call service_boing
    in al, dx                  ; Wait for retrace to end.
    test al, 8
    jnz .w1
.w2: call service_boing
    in al, dx                  ; Wait for retrace to begin.
    test al, 8
    jz .w2
    pop dx
    pop ax
    ret

; ============================================
; Start a falling-pitch boing; advance it during rendering/retrace.
; ============================================
play_boing:
    push ax
    push bx
    mov al, 0xB6
    out PORT_PIT_MODE, al      ; Channel 2: square wave, low/high bytes.
    mov bx, boing_divisors_end - boing_divisors
    mov [cs:boing_step], bl
    call set_boing_pitch

    in al, PORT_SPEAKER        ; Read speaker/gate control.
    or al, 0x03
    out PORT_SPEAKER, al       ; Enable the output and channel 2 gate.
    call read_boing_clock
    mov [cs:boing_clock], ax
    pop bx
    pop ax
    ret

service_boing:
    cmp byte [cs:boing_step], 0
    je .done
    push ax
    push bx
    call read_boing_clock
    mov bx, [cs:boing_clock]
    sub bx, ax                 ; Channel 0 counts down and wraps.
    cmp bx, BOING_STEP
    jb .restore
    sub word [cs:boing_clock], BOING_STEP
    sub byte [cs:boing_step], 2
    jz .silence
    xor bh, bh
    mov bl, [cs:boing_step]
    call set_boing_pitch
    jmp .restore
.silence:
    call silence_speaker
.restore:
    pop bx
    pop ax
.done:
    ret

read_boing_clock:
    xor al, al
    out PORT_PIT_MODE, al      ; Latch channel 0 without changing DOS timing.
    in al, PORT_PIT_CLOCK      ; Counter low byte.
    mov ah, al
    in al, PORT_PIT_CLOCK      ; Counter high byte.
    xchg al, ah
    ret

set_boing_pitch:
    mov ax, [cs:boing_divisors + bx - 2]
    out PORT_PIT_TONE, al      ; Channel 2 divisor low byte.
    mov al, ah
    out PORT_PIT_TONE, al      ; Channel 2 divisor high byte.
    ret

silence_speaker:
    in al, PORT_SPEAKER        ; Read speaker/gate control.
    and al, 0xFC
    out PORT_SPEAKER, al       ; Disable the output and channel 2 gate.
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
    mov dx, 0x3DD
    mov al, 0x40                ; Open palette write at color 0
    out dx, al
    jmp short $+2

    inc dx                      ; DX = 0x3DE
    mov si, cga_default_palette
    mov cx, 32                  ; 16 colors × 2 bytes
.cga_pal_loop:
    lodsb
    out dx, al
    jmp short $+2
    loop .cga_pal_loop

    dec dx                      ; DX = 0x3DD
    mov al, 0x80                ; Close palette write
    out dx, al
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
    mov dx, 0x3DD
    mov al, 0x65
    out dx, al
    jmp short $+2
    inc dx                      ; DX = 0x3DE
    mov al, 0x09                ; 200 lines, standard CGA
    out dx, al
    jmp short $+2

    ; Reset mode register to standard CGA
    mov dx, 0x3D8
    mov al, 0x28
    out dx, al

    pop dx
    pop ax
    ret

; ============================================
; Data Section
; ============================================

buffer_seg: dw 0
grid_seg:   dw 0
cache_seg:  dw 0
video_segment: dw VRAM_SEGMENT
orig_video_mode: db 0
realtime:   db 0
usage:      db 'Usage: PC1BOING [/R] [/E]  (/R = live rendering, /E = 86Box)', 13, 10, '$'
no_memory:  db 'Not enough memory for PC1 Boing.', 13, 10, '$'

ball_x:     dw BALL_START_X
ball_y:     dw BALL_GROUND_Y
ball_dx:    dw 3
frame:      dw 0
rotation:   dw 0
grid_on:    db 1             ; 1 = show grid, 0 = no grid
vsync_on:   db 1             ; 1 = vsync enabled, 0 = free-running
trail_on:   db 0             ; 0 = clear each frame, 1 = leave trail
full_refresh: db 1
prev_x:     dw BALL_START_X
prev_y:     dw BALL_GROUND_Y
dirty_x:    dw 0
dirty_y:    dw 0
dirty_width: dw BYTES_PER_ROW
dirty_height: dw SCREEN_HEIGHT

boing_step: db 0
boing_clock: dw 0
boing_divisors:
    dw 7986, 7186, 6386, 5586, 4786, 3986, 3186, 2386
boing_divisors_end:

cache_offsets:
%assign phase 0
%rep ROTATION_PERIOD / ROTATION_STEP
    dw phase * CACHE_FRAME_BYTES
%assign phase phase + 1
%endrep

screen_rows:
%assign row 0
%rep SCREEN_HEIGHT
    dw (row / 2) * BYTES_PER_ROW + (row & 1) * ODD_BANK
%assign row row + 1
%endrep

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

tilt_cos: dw 237                ; cos(22 degrees), scaled by 256
tilt_sin: dw 96                 ; sin(22 degrees), scaled by 256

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

program_end:
BUFFER_OFFSET equ (program_end - $$ + 0x10F) & ~15
; Fail assembly if the buffers and stack no longer fit in the COM segment.
times -((BUFFER_OFFSET + 2 * BUFFER_BYTES + CACHE_BYTES + STACK_RESERVE) >> 16) db 0
