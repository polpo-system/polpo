MODULE Coroutines0;  (** polpo: the change of stacks under Coroutines, ARMv7 *)

(* A waiting coroutine keeps a frame of 104 bytes on its stack and its stack pointer in Coroutines: r4..r12 and
  lr (r6, r8..r11 hold values across calls, r12 is the frame pointer), then d8..d15. Both procedures are leaves, the
  parameters are on the stack: the address of from at [sp], to at [sp+4], p at [sp+8].
  Switch and Launch build the same frame, so that one stored by Launch can be returned through by Switch. *)

IMPORT SYSTEM;

CONST
  SPReg = 13;

TYPE
  Proc* = PROCEDURE;

(** Switch: the registers onto this stack and its stack pointer into from, then the stack pointer to and the registers
  stored there; it returns where the coroutine of to called Switch or Launch *)
PROCEDURE Switch*(VAR from: LONGINT; to: LONGINT; p: Proc);
BEGIN
  (* ldr r0, [sp]; ldr r1, [sp, #4]; push {r4-r12, lr}; vpush {d8-d15}; mov r3, sp; str r3, [r0]; mov sp, r1 *)
  SYSTEM.CODE(0E59D0000H); SYSTEM.CODE(0E59D1004H); SYSTEM.CODE(0E92D5FF0H); SYSTEM.CODE(0ED2D8B10H);
  SYSTEM.CODE(0E1A0300DH); SYSTEM.CODE(0E5803000H); SYSTEM.CODE(0E1A0D001H);
  (* vpop {d8-d15}; pop {r4-r12, lr}; bx lr *)
  SYSTEM.CODE(0ECBD8B10H); SYSTEM.CODE(0E8BD5FF0H); SYSTEM.CODE(0E12FFF1EH);
END Switch;

(** Launch: the registers and the stack pointer into from, as Switch, then p on the stack whose top is to; p must not
  return, it ends by switching to another coroutine *)
PROCEDURE Launch*(VAR from: LONGINT; to: LONGINT; p: Proc);
BEGIN
  (* ldr r0, [sp]; ldr r1, [sp, #4]; ldr r2, [sp, #8]; push; vpush; mov r3, sp; str r3, [r0]; mov sp, r1; blx r2 *)
  SYSTEM.CODE(0E59D0000H); SYSTEM.CODE(0E59D1004H); SYSTEM.CODE(0E59D2008H); SYSTEM.CODE(0E92D5FF0H);
  SYSTEM.CODE(0ED2D8B10H); SYSTEM.CODE(0E1A0300DH); SYSTEM.CODE(0E5803000H); SYSTEM.CODE(0E1A0D001H);
  SYSTEM.CODE(0E12FFF32H);
  SYSTEM.CODE(0E7F064F0H)  (* trap 100, as HALT(100) *)
END Launch;

(** the stack pointer *)
PROCEDURE SP*(): LONGINT;
  VAR sp: LONGINT;
BEGIN
  SYSTEM.GETREG(SPReg, sp); RETURN sp
END SP;

END Coroutines0.
