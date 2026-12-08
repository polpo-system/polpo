MODULE Coroutines0;  (** polpo: the change of stacks under Coroutines, MIPS (both byte orders) *)

(* A waiting coroutine keeps a frame of 96 bytes on its stack and its stack pointer in Coroutines: ra, fp (r30),
  gp (r28), s0..s7 (the registers the compiler keeps values in across calls) at 0..40, f20, f22 .. f30 at 48..95
  (the compiler uses the even registers only; sdc1 keeps the whole double whether the FPU has 32- or 64-bit
  registers). Both procedures are leaves, the parameters are in a0..a2 (the address of from, to, p).
  Switch and Launch build the same frame, so that one stored by Launch can be returned through by Switch. *)

IMPORT SYSTEM;

CONST
  SPReg = 29;

TYPE
  Proc* = PROCEDURE;

(** Switch: the registers onto this stack and its stack pointer into from, then the stack pointer to and the registers
  stored there; it returns where the coroutine of to called Switch or Launch *)
PROCEDURE Switch*(VAR from: LONGINT; to: LONGINT; p: Proc);
BEGIN
  (* addiu sp, sp, -96; sw ra, fp, gp, s0..s7; sdc1 f20, f22 .. f30 *)
  SYSTEM.CODE(027BDFFA0H); SYSTEM.CODE(0AFBF0000H); SYSTEM.CODE(0AFBE0004H); SYSTEM.CODE(0AFBC0008H);
  SYSTEM.CODE(0AFB0000CH); SYSTEM.CODE(0AFB10010H); SYSTEM.CODE(0AFB20014H); SYSTEM.CODE(0AFB30018H);
  SYSTEM.CODE(0AFB4001CH); SYSTEM.CODE(0AFB50020H); SYSTEM.CODE(0AFB60024H); SYSTEM.CODE(0AFB70028H);
  SYSTEM.CODE(0F7B40030H); SYSTEM.CODE(0F7B60038H); SYSTEM.CODE(0F7B80040H); SYSTEM.CODE(0F7BA0048H);
  SYSTEM.CODE(0F7BC0050H); SYSTEM.CODE(0F7BE0058H);
  SYSTEM.CODE(0AC9D0000H); SYSTEM.CODE(000A0E825H);  (* sw sp, 0(a0); move sp, a1 *)
  (* lw ra, fp, gp, s0..s7; ldc1 f20, f22 .. f30; jr ra; addiu sp, sp, 96 in its delay slot *)
  SYSTEM.CODE(08FBF0000H); SYSTEM.CODE(08FBE0004H); SYSTEM.CODE(08FBC0008H); SYSTEM.CODE(08FB0000CH);
  SYSTEM.CODE(08FB10010H); SYSTEM.CODE(08FB20014H); SYSTEM.CODE(08FB30018H); SYSTEM.CODE(08FB4001CH);
  SYSTEM.CODE(08FB50020H); SYSTEM.CODE(08FB60024H); SYSTEM.CODE(08FB70028H); SYSTEM.CODE(0D7B40030H);
  SYSTEM.CODE(0D7B60038H); SYSTEM.CODE(0D7B80040H); SYSTEM.CODE(0D7BA0048H); SYSTEM.CODE(0D7BC0050H);
  SYSTEM.CODE(0D7BE0058H); SYSTEM.CODE(003E00008H); SYSTEM.CODE(027BD0060H);
END Switch;

(** Launch: the registers and the stack pointer into from, as Switch, then p on the stack whose top is to; p must not
  return, it ends by switching to another coroutine *)
PROCEDURE Launch*(VAR from: LONGINT; to: LONGINT; p: Proc);
BEGIN
  SYSTEM.CODE(027BDFFA0H); SYSTEM.CODE(0AFBF0000H); SYSTEM.CODE(0AFBE0004H); SYSTEM.CODE(0AFBC0008H);
  SYSTEM.CODE(0AFB0000CH); SYSTEM.CODE(0AFB10010H); SYSTEM.CODE(0AFB20014H); SYSTEM.CODE(0AFB30018H);
  SYSTEM.CODE(0AFB4001CH); SYSTEM.CODE(0AFB50020H); SYSTEM.CODE(0AFB60024H); SYSTEM.CODE(0AFB70028H);
  SYSTEM.CODE(0F7B40030H); SYSTEM.CODE(0F7B60038H); SYSTEM.CODE(0F7B80040H); SYSTEM.CODE(0F7BA0048H);
  SYSTEM.CODE(0F7BC0050H); SYSTEM.CODE(0F7BE0058H);
  (* sw sp, 0(a0); move sp, a1; jalr a2; nop; teq zero, zero, 100 (trap 100, as HALT(100)) *)
  SYSTEM.CODE(0AC9D0000H); SYSTEM.CODE(000A0E825H); SYSTEM.CODE(000C0F809H); SYSTEM.CODE(000000000H);
  SYSTEM.CODE(000001934H);
END Launch;

(** the stack pointer *)
PROCEDURE SP*(): LONGINT;
  VAR sp: LONGINT;
BEGIN
  SYSTEM.GETREG(SPReg, sp); RETURN sp
END SP;

END Coroutines0.
