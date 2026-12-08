MODULE Coroutines0;  (** polpo: the change of stacks under Coroutines, ARM *)

(* The compiler keeps no values in registers across calls (the caller saves what it still needs), so all a waiting
  coroutine needs is its frame pointer r12: Switch and Launch store theirs, and the end of Switch (MOV SP, FP;
  LDR FP, [SP], #4; LDR PC, [SP], #16) returns through the frame it was given. The two have the same parameters, so
  that a frame stored by Launch can be returned through by Switch. *)

IMPORT SYSTEM;

CONST
  FPReg = 12; SPReg = 13;

TYPE
  Proc* = PROCEDURE;

(** Switch: the frame pointer of this call into from, then return through the frame stored in to *)
PROCEDURE Switch*(VAR from: LONGINT; to: LONGINT; p: Proc);
BEGIN
  SYSTEM.GETREG(FPReg, from); SYSTEM.PUTREG(FPReg, to)
END Switch;

(** Launch: the frame pointer of this call into from, as Switch, then p on the stack whose top is to; p must not
  return, it ends by switching to another coroutine *)
PROCEDURE Launch*(VAR from: LONGINT; to: LONGINT; p: Proc);
BEGIN
  SYSTEM.GETREG(FPReg, from); SYSTEM.PUTREG(SPReg, to); p; HALT(100)
END Launch;

(** the stack pointer *)
PROCEDURE SP*(): LONGINT;
  VAR sp: LONGINT;
BEGIN
  SYSTEM.GETREG(SPReg, sp); RETURN sp
END SP;

END Coroutines0.
