; ============================================
; Amiga Boing Ball Demo — CGA Version
; By Retro Erik, 2026
;
; DOS .COM executable for IBM CGA compatible
; Mode 4: 320x200, palette 1 high intensity
; Colors: black, cyan, magenta, white
;
; Controls: ESC = quit
; Version 1: nasm -f bin CGABoing.asm -o CGABNG1.COM
; Version 2: add -DCACHED_BALL=1 and output CGABNG2.COM
; ============================================

[BITS 16]
CPU 186
[ORG 0x0100]

; --- Screen geometry ---
SCREEN_WIDTH    equ 320
SCREEN_HEIGHT   equ 200
ROW_BYTES       equ SCREEN_WIDTH / 4
CGA_SEGMENT     equ 0xB800
BUFFER_ODD      equ 0x2000      ; Odd scanline bank in RAM and VRAM
BUFFER_BYTES    equ 0x4000
STACK_RESERVE   equ 1024

; --- CGA palette 1, high intensity ---
COLOR_BG        equ 0           ; Black background
COLOR_GRID      equ 1           ; Cyan grid lines
COLOR_RED       equ 2           ; Magenta (red checkers)
COLOR_WHITE     equ 3           ; White checkers

; --- Ball parameters ---
BALL_RADIUS     equ 40          ; Pixels (80px diameter)
BALL_START_X    equ 160         ; Center of screen
BALL_GROUND_Y   equ 124         ; Y at floor level
BOUNCE_HEIGHT   equ 55          ; Max bounce above ground
BALL_ROWS       equ 2 * BALL_RADIUS - 1 ; Zero-width poles are skipped
ROTATION_STEP   equ 4

%ifdef CACHED_BALL
ROTATION_PERIOD equ 64          ; Two 32-unit checker bands
CACHE_ROW_BYTES equ (2 * BALL_RADIUS + 4) / 4 + 1 ; Packed row + shift padding
CACHE_FRAME_BYTES equ BALL_ROWS * CACHE_ROW_BYTES
CACHE_BYTES     equ (ROTATION_PERIOD / ROTATION_STEP) * CACHE_FRAME_BYTES
%else
CACHE_BYTES     equ 0
%endif
WORKSPACE_BYTES equ 2 * BUFFER_BYTES + CACHE_BYTES

; --- I/O and speaker timing ---
PORT_CGA_STATUS equ 0x3DA
PORT_PIT_MODE   equ 0x43
PORT_PIT_CLOCK  equ 0x40
PORT_PIT_TONE   equ 0x42
PORT_SPEAKER    equ 0x61
BOING_STEP      equ 8000        ; Channel 0 counts (~3.4 ms in BIOS mode 3)

; --- Grid layout (Amiga-style room) ---
GRID_LEFT       equ 62          ; Wall left edge
GRID_RIGHT      equ 257         ; Wall right edge (15*13 + 62)
WALL_COL_SP     equ 13          ; Column spacing (13px wide)
WALL_ROW_SP     equ 11          ; Row spacing (11px tall = square on 4:3)
WALL_BOTTOM     equ 165         ; 15 rows * 11px
FLOOR_DEPTH     equ 25          ; Floor extends 25px below wall
FLOOR_LEFT      equ 8           ; Floor widens to near-screen edges
FLOOR_RIGHT     equ 308
FLOOR_COL_SP    equ 20          ; Floor column spacing at bottom

; ============================================
; Entry Point
; ============================================
start:
    cld
    cmp sp, BUFFER_OFFSET + WORKSPACE_BYTES + STACK_RESERVE
    jae .memory_ok
    mov dx, no_memory
    mov ah, 0x09
    int 0x21
    mov ax, 0x4C01
    int 0x21
.memory_ok:
    mov ax, cs
    add ax, BUFFER_OFFSET / 16
    mov [buffer_seg], ax
    add ax, BUFFER_BYTES / 16
    mov [grid_seg], ax
%ifdef CACHED_BALL
    add ax, BUFFER_BYTES / 16
    mov [cache_seg], ax
    call build_ball_cache
%endif
    call prerender_grid

    mov ah, 0x0F
    int 0x10
    and al, 0x7F
    mov [orig_video_mode], al

    ; Set CGA mode 4 (320x200, 4 colors)
    mov ax, 0x0004
    int 0x10

    ; Select palette 1, bright, black background
    mov dx, 0x3D9
    mov al, 00110000b
    out dx, al

    ; Publish the static grid once before switching to dirty updates.
    call restore_grid
    call flip_buffer

    ; Set initial state
    mov word [ball_x], BALL_START_X
    mov word [rotation], 0

; ============================================
; Main Loop
; ============================================
main_loop:
    call calculate_bounce       ; Update ball Y from bounce table
    call find_dirty_rect
    call restore_grid
%ifdef CACHED_BALL
    call draw_cached_ball
%else
    call draw_ball              ; Render sphere-mapped ball
%endif
    call wait_vsync             ; Sync to vertical retrace
    call flip_buffer            ; Copy the changed region to VRAM

    ; React to the position just displayed, not the next frame's position.
    mov ax, [ball_x]
    cmp ax, BALL_RADIUS + 20
    jg .no_left
    mov word [ball_dx], 5
    jmp .boing
.no_left:
    cmp ax, SCREEN_WIDTH - BALL_RADIUS - 20
    jl .check_floor
    mov word [ball_dx], -5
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
    mov [ball_x], ax

    ; Check for ESC key
    mov ah, 1
    int 0x16
    jz main_loop
    mov ah, 0
    int 0x16
    cmp al, 27
    jne main_loop

    ; Silence speaker and exit
    call silence_speaker
    xor ah, ah
    mov al, [orig_video_mode]
    int 0x10
    mov ax, 0x4C00
    int 0x21

; ============================================
; Put Pixel into buffer (ES must point to buffer)
; Input: SI = x, DI = y, CL = color (0-3)
; ============================================
put_pixel:
    push ax
    push bx
    push dx

    ; Look up the AND mask and OR value for this pixel position
    mov ax, si
    and ax, 3
    mov bx, ax
    mov dl, [pixel_mask + bx]   ; AND mask (clears 2 bits)
    shl bx, 2
    xor ah, ah
    mov al, cl
    add bx, ax
    mov dh, [pixel_or + bx]    ; OR value (sets color)

    ; Compute byte offset: (y/2)*80 + x/4, odd rows at +2000h
    mov ax, di
    shr ax, 1
    mov bx, ax
    shl bx, 6                  ; *64
    shl ax, 4                  ; *16
    add bx, ax                 ; = *80
    test di, 1
    jz .even
    add bx, BUFFER_ODD
.even:
    mov ax, si
    shr ax, 2
    add bx, ax

    ; Read-modify-write
    mov al, [es:bx]
    and al, dl
    or  al, dh
    mov [es:bx], al

    pop dx
    pop bx
    pop ax
    ret

; ============================================
; Calculate Ball Y from Bounce Table
; Uses a half-sine arc: fast at ground, slow at apex
; ============================================
calculate_bounce:
    push ax
    push bx

    mov bx, [frame]
    shl bx, 1                  ; Convert the frame index to a word offset.
    and bx, 0x7E               ; Wrap to 64 entries
    mov ax, [bounce_table + bx]

    ; Scale to bounce height: y_offset = table * BOUNCE_HEIGHT / 256
    mov bx, BOUNCE_HEIGHT
    mul bx
    mov al, ah
    xor ah, ah

    ; Ball Y = ground level - offset
    mov bx, BALL_GROUND_Y
    sub bx, ax
    mov [ball_y], bx

    pop bx
    pop ax
    ret

; ============================================
; Draw Ball — Sphere-Mapped Checkerboard
;
; For each scanline of the ball:
;   1. Look up circle width from span_half table
;   2. Apply 22° tilt rotation to get (rx, ry)
;   3. Map ry → latitude angle via sphere_angle table
;   4. Normalize rx → longitude via reciprocal multiply
;   5. Combine longitude + latitude + rotation → checker color
;   6. Pack 4 pixels per CGA byte, write to buffer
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
    xor bh, bh
    mov al, [span_half + bx]
    test al, al
    jz .next_y                  ; Zero width = outside circle
    xor ah, ah
    mov [span_w], ax

    ; Check screen Y bounds
    mov di, [ball_y]
    add di, [ball_iy]
    cmp di, 0
    jl .next_y
    cmp di, SCREEN_HEIGHT
    jge .next_y

    ; Compute CGA row offset: (y/2)*80, odd rows at +2000h
    mov ax, di
    shr ax, 1
    mov bx, ax
    shl bx, 6
    shl ax, 4
    add bx, ax
    test di, 1
    jz .row_even
    add bx, BUFFER_ODD
.row_even:
    mov [row_base], bx

    ; Pre-compute tilt rotation components for this row
    ; 22° tilt: cos≈237/256, sin≈96/256
    imul ax, [ball_iy], 237     ; iy * cos
    mov [iy_cos], ax
    imul ax, [ball_iy], 96      ; iy * sin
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

    ; Align to 4-pixel CGA byte boundary
    and ax, 0xFFFC
    mov si, ax

    ; --- Process 4 pixels at a time (one CGA byte) ---
.byte_loop:
    cmp si, [scan_right]
    jg .next_y

    ; Byte offset in buffer
    mov ax, si
    shr ax, 2
    add ax, [row_base]
    mov [byte_off], ax

    mov byte [acc_byte], 0      ; Accumulated pixel colors
    mov byte [acc_mask], 0xFF   ; Accumulated clear mask

    ; Pixel 0 (bits 7:6)
    mov ax, si
    cmp ax, [scan_left]
    jl .skip_p0
    cmp ax, [scan_right]
    jg .skip_p0
    sub ax, [ball_x]
    call .get_checker
    shl al, 6
    or [acc_byte], al
    and byte [acc_mask], 00111111b
.skip_p0:

    ; Pixel 1 (bits 5:4)
    lea ax, [si+1]
    cmp ax, [scan_left]
    jl .skip_p1
    cmp ax, [scan_right]
    jg .skip_p1
    sub ax, [ball_x]
    call .get_checker
    shl al, 4
    or [acc_byte], al
    and byte [acc_mask], 11001111b
.skip_p1:

    ; Pixel 2 (bits 3:2)
    lea ax, [si+2]
    cmp ax, [scan_left]
    jl .skip_p2
    cmp ax, [scan_right]
    jg .skip_p2
    sub ax, [ball_x]
    call .get_checker
    shl al, 2
    or [acc_byte], al
    and byte [acc_mask], 11110011b
.skip_p2:

    ; Pixel 3 (bits 1:0)
    lea ax, [si+3]
    cmp ax, [scan_left]
    jl .skip_p3
    cmp ax, [scan_right]
    jg .skip_p3
    sub ax, [ball_x]
    call .get_checker
    or [acc_byte], al
    and byte [acc_mask], 11111100b
.skip_p3:

    ; Write accumulated byte to buffer
    mov bx, [byte_off]
    cmp byte [acc_mask], 0xFF
    je .byte_next               ; No ball pixels — skip
    cmp byte [acc_mask], 0
    jne .partial
    mov al, [acc_byte]          ; All 4 pixels are ball — direct write
    mov [es:bx], al
    jmp .byte_next
.partial:
    mov al, [es:bx]            ; Partial — read-modify-write
    and al, [acc_mask]
    or  al, [acc_byte]
    mov [es:bx], al

.byte_next:
    add si, 4
    jmp .byte_loop

; --- Sphere-mapped checker color ---
; Input:  AX = ix (horizontal offset from ball center)
; Output: AL = CGA color (2=magenta or 3=white)
.get_checker:
    ; Rotate (ix, iy) by 22° tilt
    ; rx = ix*cos + iy*sin,  ry = -ix*sin + iy*cos
    imul cx, ax, 237            ; ix * cos
    add cx, [iy_sin]            ; + iy * sin
    imul dx, ax, -96            ; -ix * sin
    add dx, [iy_cos]            ; + iy * cos
    sar cx, 8                   ; rx (fixed-point >> 8)
    sar dx, 8                   ; ry
    push cx                     ; Save rx for longitude

    ; --- Latitude from ry ---
    mov ax, dx
    mov cx, ax                  ; cx = signed ry
    test ax, ax
    jns .ry_pos
    neg ax
.ry_pos:
    cmp ax, BALL_RADIUS
    jle .ry_ok
    mov ax, BALL_RADIUS
.ry_ok:
    mov bx, ax                  ; bx = |ry|

    ; Look up circle width at this latitude (for normalization)
    xor ah, ah
    mov al, [span_half + bx]
    mov [rot_span], ax

    ; Look up latitude angle from sphere table
    mov al, [sphere_angle + bx]
    test cx, cx
    jns .lat_pos
    neg ax
.lat_pos:
    sar ax, 5                   ; Scale to checker grid
    mov [rot_lat], ax

    ; --- Longitude from rx ---
    pop ax                      ; Restore rx
    mov cx, ax                  ; cx = signed rx
    test ax, ax
    jns .rx_pos
    neg ax
.rx_pos:
    cmp ax, BALL_RADIUS
    jle .rx_ok
    mov ax, BALL_RADIUS
.rx_ok:
    ; Normalize |rx| to sphere surface via reciprocal multiply
    ; normalized = |rx| * (R * 256 / rot_span) >> 8
    cmp word [rot_span], 0
    je .edge
    mov bx, [rot_span]
    shl bx, 1
    mul word [recip_R + bx]     ; DX:AX = |rx| * reciprocal
    mov al, ah
    mov ah, dl                  ; AX = result >> 8
    cmp ax, BALL_RADIUS
    jle .norm_ok
    mov ax, BALL_RADIUS
.norm_ok:
    ; Look up longitude angle
    mov bx, ax
    xor ah, ah
    mov al, [sphere_angle + bx]
    test cx, cx
    jns .lon_pos
    neg ax
.lon_pos:
    ; Combine: (longitude + rotation) / 32 + latitude → checker parity
    add ax, [rotation]
    sar ax, 5
    add ax, [rot_lat]
    and al, 1
    add al, COLOR_RED           ; 0→magenta, 1→white
    ret

.edge:
    mov al, COLOR_RED
    ret

.next_y:
    inc word [ball_iy]
    cmp word [ball_iy], BALL_RADIUS + 1
    jl .y_loop

    pop es
    popa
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

; ============================================
; Prerender Grid (called once at startup)
;
; Amiga-style room: 15x15 back wall + 3-row perspective floor
; Wall cells are 13x11 pixels (square on 4:3 CRT)
; Floor fans out from wall width to ~95% screen width
; ============================================
prerender_grid:
    pusha
    push es

    ; Clear grid buffer to black
    mov ax, [grid_seg]
    mov es, ax
    xor di, di
    xor ax, ax
    mov cx, ROW_BYTES * SCREEN_HEIGHT / 4
    rep stosw
    mov di, BUFFER_ODD
    mov cx, ROW_BYTES * SCREEN_HEIGHT / 4
    rep stosw

    ; --- Back wall: 16 vertical lines ---
    mov word [g_idx], 0
.wall_v_loop:
    cmp word [g_idx], 16
    jge .wall_h_start
    mov ax, [g_idx]
    imul ax, ax, WALL_COL_SP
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
    ; --- Back wall: 16 horizontal lines ---
    mov word [g_idx], 0
.wall_h_loop:
    cmp word [g_idx], 16
    jge .floor_vlines
    mov ax, [g_idx]
    imul ax, ax, WALL_ROW_SP
    mov di, ax
    mov si, GRID_LEFT
.wall_h_x:
    cmp si, GRID_RIGHT + 1
    jge .wall_h_next
    mov cl, COLOR_GRID
    call put_pixel
    inc si
    jmp .wall_h_x
.wall_h_next:
    inc word [g_idx]
    jmp .wall_h_loop

.floor_vlines:
    ; --- Floor: 16 vertical lines fanning from wall to screen edges ---
    mov word [g_idx], 0
.fv_col_loop:
    cmp word [g_idx], 16
    jge .floor_hlines

    ; Top of line: wall grid position
    mov ax, [g_idx]
    imul ax, ax, WALL_COL_SP
    add ax, GRID_LEFT
    mov [g_x], ax

    ; Bottom of line: floor grid position
    mov ax, [g_idx]
    imul ax, ax, FLOOR_COL_SP
    add ax, FLOOR_LEFT
    mov [g_base], ax

    ; Interpolate x from wall to floor across FLOOR_DEPTH rows
    mov di, WALL_BOTTOM + 1
.fv_y_loop:
    cmp di, 191
    jge .fv_col_next
    mov ax, di
    sub ax, WALL_BOTTOM         ; t = distance below wall
    mov bx, [g_base]
    sub bx, [g_x]              ; delta_x = floor_x - wall_x
    imul bx                     ; DX:AX = t * delta_x
    mov bx, FLOOR_DEPTH
    idiv bx                     ; AX = interpolated offset
    add ax, [g_x]
    cmp ax, 0
    jl .fv_y_skip
    cmp ax, 319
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
    ; --- Floor: 3 horizontal lines at perspective boundaries ---
    mov word [g_idx], 0
.fh_loop:
    cmp word [g_idx], 3
    jge .grid_done

    mov bx, [g_idx]
    shl bx, 1
    mov di, [floor_ytab + bx]

    ; Interpolate left edge
    mov ax, di
    sub ax, WALL_BOTTOM
    mov bx, FLOOR_LEFT - GRID_LEFT
    imul bx
    mov bx, FLOOR_DEPTH
    idiv bx
    add ax, GRID_LEFT
    mov [g_base], ax

    ; Interpolate right edge
    mov ax, di
    sub ax, WALL_BOTTOM
    mov bx, FLOOR_RIGHT - GRID_RIGHT
    imul bx
    mov bx, FLOOR_DEPTH
    idiv bx
    add ax, GRID_RIGHT
    mov [g_right], ax

    ; Draw horizontal line
    mov si, [g_base]
.fh_x_loop:
    cmp si, [g_right]
    jg .fh_next
    mov cl, COLOR_GRID
    call put_pixel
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
; Find the byte-aligned rectangle covering both ball positions.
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
    shr ax, 2
    mov [dirty_x], ax
    add bx, BALL_RADIUS
    shr bx, 2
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
    add bx, BALL_ROWS
    mov [dirty_height], bx
    sub ax, BALL_RADIUS - 1
    mov [dirty_y], ax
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

    call copy_dirty_rect
    pop es
    pop ds
    popa
    ret

; ============================================
; Copy the affected region from the back buffer to CGA VRAM.
; ============================================
flip_buffer:
    pusha
    push ds
    push es

    mov ax, [buffer_seg]
    mov ds, ax
    mov ax, CGA_SEGMENT
    mov es, ax

    call copy_dirty_rect
    pop es
    pop ds
    popa
    ret

copy_dirty_rect:
    mov bx, [cs:dirty_y]
    shl bx, 1
    mov bx, [cs:cga_rows + bx]
    add bx, [cs:dirty_x]
    mov dx, [cs:dirty_height]
    mov bp, [cs:dirty_width]
.row:
    mov si, bx
    mov di, bx
    mov cx, bp
    shr cx, 1
    rep movsw
    adc cx, cx                 ; Copy the last byte for odd widths.
    rep movsb
    xor bx, BUFFER_ODD
    test bx, BUFFER_ODD
    jnz .next
    add bx, ROW_BYTES
.next:
    dec dx
    jnz .row
    ret

%ifdef CACHED_BALL
; ============================================
; Render each rotation phase once against transparent pixels (color 0).
; ============================================
build_ball_cache:
    mov es, [buffer_seg]
    xor di, di
    xor ax, ax
    mov cx, BUFFER_BYTES / 2
    rep stosw

    mov es, [cache_seg]
    mov word [ball_x], BALL_RADIUS
    mov word [ball_y], BALL_RADIUS - 1
    xor di, di
.phase:
    call draw_ball
    push ds
    mov ds, [buffer_seg]
    xor bx, bx
.row:
    mov si, [cs:cga_rows + bx]
    mov cx, CACHE_ROW_BYTES - 1
    rep movsb
    xor al, al
    stosb                      ; Padding for pixel shifts in the blitter.
    add bx, 2
    cmp bx, 2 * BALL_ROWS
    jb .row
    pop ds
    add word [rotation], ROTATION_STEP
    cmp word [rotation], ROTATION_PERIOD
    jb .phase
    ret

draw_cached_ball:
    pusha
    push ds
    push es
    mov es, [buffer_seg]
    mov dx, [ball_x]
    sub dx, BALL_RADIUS
    mov cx, dx
    and cx, 3
    shl cl, 1                  ; Two bits per pixel.
    shr dx, 2
    mov bx, [ball_y]
    sub bx, BALL_RADIUS - 1
    shl bx, 1
    mov ax, [rotation]
    and ax, ROTATION_PERIOD - 1
    shr ax, 2
    imul si, ax, CACHE_FRAME_BYTES
    mov ds, [cache_seg]
    mov bp, BALL_ROWS
.row:
    call service_boing
    mov di, [cs:cga_rows + bx]
    add di, dx
    push dx
    xor ah, ah
    mov ch, CACHE_ROW_BYTES
.packed:
    lodsb
    mov dh, al
    shr ax, cl                 ; AH holds the preceding source byte.
    mov ah, dh
    test al, al
    jz .transparent
    mov dl, al
    and dl, 0xAA               ; Both ball colors have the high bit set.
    cmp dl, 0xAA
    je .opaque
    mov dh, dl
    shr dl, 1
    or dl, dh
    not dl                     ; Keep the grid only in transparent pairs.
    and dl, [es:di]
    or al, dl
.opaque:
    mov [es:di], al
.transparent:
    inc di
    dec ch
    jnz .packed
    pop dx
    add bx, 2
    dec bp
    jnz .row
    pop es
    pop ds
    popa
    ret
%endif

; ============================================
; Wait for Vertical Retrace (bit 3 of port 3DAh)
; ============================================
wait_vsync:
    push ax
    push dx
    mov dx, PORT_CGA_STATUS
.w1: call service_boing
    in al, dx                   ; Wait for retrace to end
    test al, 8
    jnz .w1
.w2: call service_boing
    in al, dx                   ; Wait for retrace to begin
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
    out PORT_PIT_MODE, al       ; Channel 2: square wave, low/high bytes.
    mov bx, boing_divisors_end - boing_divisors
    mov [boing_step], bl
    call set_boing_pitch

    in al, PORT_SPEAKER        ; Read speaker/gate control.
    or al, 0x03
    out PORT_SPEAKER, al       ; Enable the output and channel 2 gate.
    call read_boing_clock
    mov [boing_clock], ax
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
    out PORT_PIT_MODE, al       ; Latch channel 0 without changing DOS timing.
    in al, PORT_PIT_CLOCK       ; Counter low byte.
    mov ah, al
    in al, PORT_PIT_CLOCK       ; Counter high byte.
    xchg al, ah
    ret

set_boing_pitch:
    mov ax, [cs:boing_divisors + bx - 2]
    out PORT_PIT_TONE, al       ; Channel 2 divisor low byte.
    mov al, ah
    out PORT_PIT_TONE, al       ; Channel 2 divisor high byte.
    ret

silence_speaker:
    in al, PORT_SPEAKER        ; Read speaker/gate control.
    and al, 0xFC
    out PORT_SPEAKER, al       ; Disable the output and channel 2 gate.
    ret

; ============================================
; Data Section
; ============================================

; --- Buffer segment addresses (computed at startup) ---
buffer_seg: dw 0
grid_seg:   dw 0
%ifdef CACHED_BALL
cache_seg:  dw 0
%endif
orig_video_mode: db 0
no_memory:  db 'Not enough memory for CGA Boing.', 13, 10, '$'

; --- Ball state ---
ball_x:     dw BALL_START_X
ball_y:     dw BALL_GROUND_Y
ball_dx:    dw 5
frame:      dw 0
rotation:   dw 0
prev_x:     dw BALL_START_X
prev_y:     dw BALL_GROUND_Y
dirty_x:    dw 0
dirty_y:    dw 0
dirty_width: dw ROW_BYTES
dirty_height: dw SCREEN_HEIGHT

boing_step: db 0
boing_clock: dw 0
boing_divisors:
    dw 7986, 7186, 6386, 5586, 4786, 3986, 3186, 2386
boing_divisors_end:

cga_rows:
%assign row 0
%rep SCREEN_HEIGHT
    dw (row / 2) * ROW_BYTES + (row & 1) * BUFFER_ODD
%assign row row + 1
%endrep

; --- Bounce table (64 entries, half-sine arc 0..255..0) ---
; One entry per frame.
bounce_table:
    dw 0, 13, 25, 37, 50, 62, 74, 86
    dw 98, 109, 120, 131, 142, 152, 162, 171
    dw 180, 189, 197, 205, 212, 219, 225, 231
    dw 236, 240, 244, 247, 250, 252, 254, 255
    dw 255, 255, 254, 252, 250, 247, 244, 240
    dw 236, 231, 225, 219, 212, 205, 197, 189
    dw 180, 171, 162, 152, 142, 131, 120, 109
    dw 98, 86, 74, 62, 50, 37, 25, 13

; --- Sphere-mapping lookup tables ---

; sphere_angle[x] = asin(x/R) * 128 / (pi/2)
; Maps pixel offset 0..R to angular position 0..128
sphere_angle:
    db 0, 2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 24, 26, 29, 31
    db 33, 35, 38, 40, 42, 45, 47, 49, 52, 54, 57, 60, 63, 66, 69, 72
    db 75, 79, 82, 86, 91, 95, 102, 109, 128

; span_half[iy] = floor(sqrt(R^2 - iy^2))
; Circle half-width at each row offset from center
span_half:
    db 40, 39, 39, 39, 39, 39, 39, 39, 39, 38
    db 38, 38, 38, 37, 37, 37, 36, 36, 35, 35
    db 34, 34, 33, 32, 32, 31, 30, 29, 28, 27
    db 26, 25, 24, 22, 21, 19, 17, 15, 12, 8
    db 0

; recip_R[s] = round(R * 256 / s)
; Replaces per-pixel division with multiply+shift
recip_R:
    dw 0                                            ; s=0 (unused)
    dw 10240, 5120, 3413, 2560, 2048, 1707, 1463, 1280
    dw 1138, 1024, 931, 853, 788, 731, 683, 640
    dw 602, 569, 539, 512, 488, 465, 445, 427
    dw 410, 394, 379, 366, 353, 341, 330, 320
    dw 310, 301, 293, 284, 277, 269, 263, 256

; --- CGA pixel packing tables ---

; AND mask to clear 2 bits at pixel position (x & 3)
pixel_mask:
    db 00111111b, 11001111b, 11110011b, 11111100b

; OR value for each (position, color) combination
; Index = position * 4 + color
pixel_or:
    db 00000000b, 01000000b, 10000000b, 11000000b  ; pos 0 (bits 7:6)
    db 00000000b, 00010000b, 00100000b, 00110000b  ; pos 1 (bits 5:4)
    db 00000000b, 00000100b, 00001000b, 00001100b  ; pos 2 (bits 3:2)
    db 00000000b, 00000001b, 00000010b, 00000011b  ; pos 3 (bits 1:0)

program_end:
BUFFER_OFFSET equ (program_end - $$ + 0x10F) & ~15
; Fail assembly if the buffers and stack no longer fit in the COM segment.
times -((BUFFER_OFFSET + WORKSPACE_BYTES + STACK_RESERVE) >> 16) db 0
