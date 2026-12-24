# =============================================================================
# SF2000 Rev. 3A -- Quartus pin assignments for the MAX 10
#
# GENERATED from the KiCad netlist. Do not hand-edit; regenerate instead.
#   source netlist : 68236bf7-SF2000.net
#   device         : 10M04SCU324C8G
#   user I/O       : 161 assigned, 76 balls left unassigned
#
# Top-level port names are the KiCad net names verbatim. Keep that convention:
# schematic net name == Verilog port name == assignment below, so the three
# can never drift apart. For a bus port such as A[23:1], change the -to target
# to A[1] .. A[23] and keep the PIN_ column as it stands.
#
# HOW TO APPLY. Adding this file to the project does nothing -- Quartus treats
# project files as design sources and never executes them. Run it instead:
#
#   from a shell, project closed in the GUI:
#       quartus_sh -t sf2000_rev3a_pins.tcl
#
#   or from the GUI, project open:
#       View -> Utility Windows -> Tcl Console
#       source sf2000_rev3a_pins.tcl
#
# Either way it writes the assignments into the revision's settings file --
# main_top.qsf, named after the REVISION and not the project -- where they stay, so
# this is a regeneration tool rather than a build step. Commit the .qsf.
# =============================================================================

package require ::quartus::project

# Works whether or not a project is already open, so the same file serves both
# the shell and the GUI Tcl console.
set _opened_here 0
if { ![is_project_open] } {
    project_open SF2000 -revision main_top
    set _opened_here 1
}

# ---- device ----------------------------------------------------------------
set_global_assignment -name FAMILY "MAX 10 FPGA"
set_global_assignment -name DEVICE 10M04SCU324C8G
set_global_assignment -name DEVICE_FILTER_PACKAGE UBGA
set_global_assignment -name DEVICE_FILTER_PIN_COUNT 324
set_global_assignment -name DEVICE_FILTER_SPEED_GRADE 8

# ---- THE SETTING THAT MATTERS -----------------------------------------------
# 28 FPGA balls are hard-wired to live Amiga bus signals through CBT channels
# that are always on (U4 bank 1 /1OE and U6 bank 2 /2OE are tied to GND). The
# Quartus default for reserved pins is "As output driving ground", which would
# have the FPGA pull those bus lines low the moment it configures, while the
# motherboard is driving them. That is a short between the FPGA and Agnus,
# Paula, the ROM and anything else on the bus.
#
# This must be set before any bitstream reaches a board that is in a machine.
set_global_assignment -name RESERVE_ALL_UNUSED_PINS "AS INPUT TRI-STATED"
set_global_assignment -name RESERVE_ALL_UNUSED_PINS_NO_OUTPUT_GND "AS INPUT TRI-STATED"

# Weak pull-ups during configuration are a partial measure only -- they do not
# cover the whole configuration window, which is why RN7 exists in hardware.
set_global_assignment -name ENABLE_DEVICE_WIDE_RESET OFF

# ---- I/O standard ------------------------------------------------------------
# Every VCCIO on this board is on the 3V3 rail, so one standard covers all banks.
set_global_assignment -name STRATIX_DEVICE_IO_STANDARD "3.3-V LVTTL"

# ---- Clocks ----------------------------------------------------------------------
set_location_assignment PIN_K12  -to C7M_3V3             ;# CLK2p/IO_127
set_location_assignment PIN_K18  -to CLKCPU              ;# IO_131 via R4
set_location_assignment PIN_P4   -to CLK_SDRAM           ;# PLL_L_CLKOUTp/IO_171
set_location_assignment PIN_M3   -to OSC_CLK             ;# CLK0p/IO_146

# ---- Amiga address bus -----------------------------------------------------------
set_location_assignment PIN_N18  -to A0_3V3              ;# IO_167
set_location_assignment PIN_T16  -to A10_3V3             ;# IO_212
set_location_assignment PIN_T15  -to A11_3V3             ;# IO_211
set_location_assignment PIN_U17  -to A12_3V3             ;# IO_228
set_location_assignment PIN_V17  -to A13_3V3             ;# IO_245
set_location_assignment PIN_U16  -to A14_3V3             ;# IO_227
set_location_assignment PIN_V16  -to A15_3V3             ;# IO_244
set_location_assignment PIN_U15  -to A16_3V3             ;# IO_226
set_location_assignment PIN_V15  -to A17_3V3             ;# IO_243
set_location_assignment PIN_V14  -to A18_3V3             ;# IO_242
set_location_assignment PIN_T14  -to A19_3V3             ;# IO_210
set_location_assignment PIN_P16  -to A1_3V3              ;# IO_177
set_location_assignment PIN_T13  -to A20_3V3             ;# IO_209
set_location_assignment PIN_T12  -to A21_3V3             ;# IO_208
set_location_assignment PIN_T11  -to A22_3V3             ;# VREFB4N0/IO_207
set_location_assignment PIN_T10  -to A23_3V3             ;# IO_206
set_location_assignment PIN_P18  -to A2_3V3              ;# IO_179
set_location_assignment PIN_P17  -to A3_3V3              ;# VREFB5N0/IO_178
set_location_assignment PIN_R18  -to A4_3V3              ;# IO_196
set_location_assignment PIN_R17  -to A5_3V3              ;# IO_195
set_location_assignment PIN_T18  -to A6_3V3              ;# IO_214
set_location_assignment PIN_T17  -to A7_3V3              ;# IO_213
set_location_assignment PIN_U18  -to A8_3V3              ;# IO_229
set_location_assignment PIN_R16  -to A9_3V3              ;# IO_194

# ---- Amiga data bus --------------------------------------------------------------
set_location_assignment PIN_C15  -to D0_3V3              ;# IO_45
set_location_assignment PIN_H16  -to D10_3V3             ;# IO_105
set_location_assignment PIN_H15  -to D11_3V3             ;# IO_104
set_location_assignment PIN_J15  -to D12_3V3             ;# IO_117
set_location_assignment PIN_K15  -to D13_3V3             ;# IO_128
set_location_assignment PIN_K16  -to D14_3V3             ;# IO_129
set_location_assignment PIN_L16  -to D15_3V3             ;# IO_141
set_location_assignment PIN_C16  -to D1_3V3              ;# IO_46
set_location_assignment PIN_D14  -to D2_3V3              ;# IO_60
set_location_assignment PIN_E14  -to D3_3V3              ;# IO_68
set_location_assignment PIN_E15  -to D4_3V3              ;# IO_69
set_location_assignment PIN_E16  -to D5_3V3              ;# IO_70
set_location_assignment PIN_F16  -to D6_3V3              ;# IO_80
set_location_assignment PIN_F15  -to D7_3V3              ;# IO_79
set_location_assignment PIN_G15  -to D8_3V3              ;# IO_91
set_location_assignment PIN_G16  -to D9_3V3              ;# IO_92

# ---- Bus control -----------------------------------------------------------------
set_location_assignment PIN_K17  -to AS_CPU_3V3          ;# CLK3n/IO_130
set_location_assignment PIN_T7   -to AS_MB_3V3           ;# IO_203
set_location_assignment PIN_G17  -to AVEC                ;# IO_93
set_location_assignment PIN_G18  -to BERR_3V3            ;# IO_94
set_location_assignment PIN_V12  -to BGACK_3V3           ;# IO_240
set_location_assignment PIN_U12  -to BG_3V3              ;# IO_224
set_location_assignment PIN_D18  -to BG_CPU_3V3          ;# IO_64
set_location_assignment PIN_V11  -to BOSS_3V3            ;# IO_239
set_location_assignment PIN_T8   -to BR_3V3              ;# IO_204
set_location_assignment PIN_E17  -to BR_CPU_3V3          ;# IO_71
set_location_assignment PIN_K11  -to CDAC_3V3            ;# CLK2n/IO_126
set_location_assignment PIN_L8   -to CLK7M_3V3           ;# CLK1p/IO_136
set_location_assignment PIN_D17  -to DTACK_CPU_3V3       ;# IO_63
set_location_assignment PIN_T6   -to DTACK_MB_3V3        ;# IO_202
set_location_assignment PIN_L17  -to E_3V3               ;# CLK3p/IO_142
set_location_assignment PIN_M17  -to FC0_3V3             ;# IO_156
set_location_assignment PIN_M18  -to FC1_3V3             ;# IO_157
set_location_assignment PIN_J16  -to FC2_3V3             ;# IO_118
set_location_assignment PIN_E18  -to HLT_3V3             ;# IO_72
set_location_assignment PIN_C13  -to LDS_3V3             ;# IO_43
set_location_assignment PIN_V9   -to OVR_3V3             ;# IO_237
set_location_assignment PIN_F18  -to RST_3V3             ;# IO_81/VREFB6N0
set_location_assignment PIN_C18  -to RW_3V3              ;# IO_48
set_location_assignment PIN_C14  -to UDS_3V3             ;# IO_44
set_location_assignment PIN_U13  -to VMA_3V3             ;# IO_225
set_location_assignment PIN_V13  -to VPA_3V3             ;# IO_241
set_location_assignment PIN_T9   -to XRDY_3V3            ;# IO_205

# ---- Interrupts ------------------------------------------------------------------
set_location_assignment PIN_R8   -to CP_INT6_3V3         ;# IO_186
set_location_assignment PIN_V10  -to INT2_3V3            ;# IO_238
set_location_assignment PIN_U11  -to INT6_3V3            ;# IO_223
set_location_assignment PIN_J18  -to IPL0_3V3            ;# IO_119
set_location_assignment PIN_H18  -to IPL1_3V3            ;# IO_107
set_location_assignment PIN_H17  -to IPL2_3V3            ;# IO_106

# ---- Autoconfig ------------------------------------------------------------------
set_location_assignment PIN_U9   -to CFGIN_3V3           ;# IO_222
set_location_assignment PIN_V8   -to CFGOUT_3V3          ;# IO_236

# ---- Buffer control --------------------------------------------------------------
set_location_assignment PIN_L18  -to DATA_DIR            ;# IO_143
set_location_assignment PIN_U8   -to OE_ABUS             ;# IO_221
set_location_assignment PIN_R6   -to OE_D_HIGH           ;# IO_185
set_location_assignment PIN_P6   -to OE_D_LOW            ;# IO_173

# ---- SDRAM -----------------------------------------------------------------------
set_location_assignment PIN_N7   -to A0_SDRAM            ;# IO_161
set_location_assignment PIN_K8   -to A10_SDRAM           ;# CLK1n/IO_125
set_location_assignment PIN_R3   -to A11_SDRAM           ;# IO_182
set_location_assignment PIN_R4   -to A12_SDRAM           ;# IO_183
set_location_assignment PIN_M7   -to A1_SDRAM            ;# IO_148
set_location_assignment PIN_L7   -to A2_SDRAM            ;# IO_135
set_location_assignment PIN_N8   -to A3_SDRAM            ;# IO_162
set_location_assignment PIN_P3   -to A4_SDRAM            ;# IO_170
set_location_assignment PIN_P2   -to A5_SDRAM            ;# IO_169
set_location_assignment PIN_T4   -to A6_SDRAM            ;# IO_200
set_location_assignment PIN_P5   -to A7_SDRAM            ;# IO_172
set_location_assignment PIN_R5   -to A8_SDRAM            ;# IO_184
set_location_assignment PIN_T3   -to A9_SDRAM            ;# IO_199
set_location_assignment PIN_M2   -to BA0_SDRAM           ;# IO_145
set_location_assignment PIN_L3   -to BA1_SDRAM           ;# CLK0n/IO_134
set_location_assignment PIN_N3   -to CAS_SDRAM           ;# DPCLK1/IO_159
set_location_assignment PIN_T5   -to CKE_SDRAM           ;# IO_201
set_location_assignment PIN_M4   -to CS_SDRAM            ;# DPCLK0/IO_147
set_location_assignment PIN_V7   -to DQ7                 ;# IO_235
set_location_assignment PIN_V3   -to DQ0                 ;# IO_231
set_location_assignment PIN_U5   -to DQ1                 ;# IO_218
set_location_assignment PIN_T1   -to DQ10                ;# IO_197
set_location_assignment PIN_T2   -to DQ11                ;# IO_198
set_location_assignment PIN_U1   -to DQ12                ;# IO_215
set_location_assignment PIN_U2   -to DQ13                ;# IO_216
set_location_assignment PIN_V2   -to DQ14                ;# IO_230
set_location_assignment PIN_U3   -to DQ15                ;# IO_217
set_location_assignment PIN_V4   -to DQ2                 ;# IO_232
set_location_assignment PIN_U6   -to DQ3                 ;# VREFB3N0/IO_219
set_location_assignment PIN_V5   -to DQ4                 ;# IO_233
set_location_assignment PIN_U7   -to DQ5                 ;# IO_220
set_location_assignment PIN_V6   -to DQ6                 ;# IO_234
set_location_assignment PIN_R1   -to DQ8                 ;# VREFB2N0/IO_180
set_location_assignment PIN_R2   -to DQ9                 ;# IO_181
set_location_assignment PIN_N1   -to LDQM_SDRAM          ;# IO_158
set_location_assignment PIN_M1   -to RAS_SDRAM           ;# IO_144
set_location_assignment PIN_P1   -to UDQM_SDRAM          ;# IO_168
set_location_assignment PIN_N4   -to WE_SDRAM            ;# PLL_L_CLKOUTn/IO_160

# ---- SPI flash (U9) --------------------------------------------------------------
set_location_assignment PIN_B18  -to MISO                ;# IO_31
set_location_assignment PIN_C17  -to MOSI                ;# IO_47 via R5
set_location_assignment PIN_D12  -to PROG_DET            ;# IO_58
set_location_assignment PIN_B17  -to SCLK                ;# IO_30 via R6
set_location_assignment PIN_B16  -to SS_W25Q16           ;# IO_29

# ---- micro SD (J8) ---------------------------------------------------------------
set_location_assignment PIN_C7   -to SD_CD               ;# IO_37
set_location_assignment PIN_A12  -to SD_CLK              ;# IO_11
set_location_assignment PIN_A4   -to SD_CS               ;# IO_3
set_location_assignment PIN_A6   -to SD_D1               ;# IO_5
set_location_assignment PIN_B4   -to SD_D2               ;# IO_20
set_location_assignment PIN_A5   -to SD_MISO             ;# IO_4
set_location_assignment PIN_B5   -to SD_MOSI             ;# IO_21

# ---- Clockport (J12) -------------------------------------------------------------
set_location_assignment PIN_B12  -to CP_A2_3V3           ;# IO_26
set_location_assignment PIN_A13  -to CP_A3_3V3           ;# IO_12
set_location_assignment PIN_B13  -to CP_A4_3V3           ;# IO_27
set_location_assignment PIN_A14  -to CP_A5_3V3           ;# IO_13
set_location_assignment PIN_B11  -to CP_BUF_OE           ;# IO_25
set_location_assignment PIN_A16  -to CP_CS_3V3           ;# IO_15/VREFB7N0
set_location_assignment PIN_A7   -to CP_D0_3V3           ;# IO_6
set_location_assignment PIN_B7   -to CP_D1_3V3           ;# IO_22/VREFB8N0
set_location_assignment PIN_A8   -to CP_D2_3V3           ;# IO_7
set_location_assignment PIN_B8   -to CP_D3_3V3           ;# IO_23/DEV_CLRn
set_location_assignment PIN_A9   -to CP_D4_3V3           ;# IO_8
set_location_assignment PIN_B9   -to CP_D5_3V3           ;# IO_24
set_location_assignment PIN_A10  -to CP_D6_3V3           ;# IO_9
set_location_assignment PIN_A11  -to CP_D7_3V3           ;# IO_10
set_location_assignment PIN_C11  -to CP_D_DIR            ;# IO_41
set_location_assignment PIN_A15  -to CP_IORD_3V3         ;# IO_14
set_location_assignment PIN_B14  -to CP_IOWR_3V3         ;# IO_28
set_location_assignment PIN_D10  -to CP_RESET            ;# IO_57
set_location_assignment PIN_C10  -to CP_RTC_CS_3V3       ;# IO_40

# ---- RP2354A (U16) ---------------------------------------------------------------
set_location_assignment PIN_D13  -to IRQ_RP2354          ;# IO_59
set_location_assignment PIN_A17  -to SS_RP2354           ;# IO_16

# ---- Jumpers & switch ------------------------------------------------------------
set_location_assignment PIN_G1   -to JP1                 ;# IO_82
set_location_assignment PIN_R10  -to JP2                 ;# IO_188
set_location_assignment PIN_P10  -to JP3                 ;# IO_174
set_location_assignment PIN_H1   -to RAMSZ0              ;# IO_95
set_location_assignment PIN_J1   -to RAMSZ1              ;# IO_108
set_location_assignment PIN_K2   -to RAMSZ2              ;# IO_121
set_location_assignment PIN_K1   -to RAMSZ3              ;# IO_120

# ---- Pins Quartus owns -------------------------------------------------------
# JTAG and configuration pins. Do NOT assign these as user I/O; Quartus places
# them itself and an explicit assignment collides with it.
#   PIN_G9   CONFIG_SEL   net=(open)         <-- correctly left open: a single-image SC part has nothing to select
#   PIN_H8   CONF_DONE    net=CONF_DONE   
#   PIN_H7   JTAGEN       net=(open)         <-- no external pull-up on this board; relies on the internal 25k
#   PIN_J8   TCK          net=TCK         
#   PIN_H3   TDI          net=TDI         
#   PIN_H4   TDO          net=TDO         
#   PIN_J7   TMS          net=TMS         
#   PIN_H9   nCONFIG      net=nCONFIG     
#   PIN_G8   nSTATUS      net=nSTATUS     

# ---- Unassigned user-I/O balls (76) ----------------------------------------
# Not connected in the schematic. They fall under RESERVE_ALL_UNUSED_PINS above.
#   A2  A3  B1  B2  B3  C1  C2  C4  C5  C6
#   C8  C9  C12  D1  D2  D4  D5  D6  D7  D8
#   D9  D15  D16  E1  E4  E5  F1  F2  F5  F10
#   F11  F12  G3  G6  G7  G10  G11  G12  H2  H6
#   H11  H12  J2  J3  J4  J6  J11  J12  K3  K4
#   K7  L1  L2  L10  L11  L12  L15  M8  M9  M10
#   M11  M12  M15  M16  N11  N14  N15  N16  P14  P15
#   R9  R11  R12  R13  R14  R15

# ---- commit --------------------------------------------------------------
export_assignments
if { $_opened_here } { project_close }
puts "sf2000 pins: 161 assignments written to the revision .qsf"
