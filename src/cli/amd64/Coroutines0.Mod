MODULE Coroutines0;  (** polpo: the change of stacks under Coroutines, x86-64 *)

(* A waiting coroutine keeps a frame of 104 bytes on its stack, below its return address, and its stack pointer in
  Coroutines: rbx, rbp (the frame pointer), r12..r15 (the registers the compiler keeps values in across calls) at 0..47,
  xmm8..xmm14 at 48..103, 8 bytes each. Switch and Launch build the same frame, so that one stored by Launch can be
  returned through by Switch. Both are leaf procedures: the parameters are in r8..r10 (the address of from, to, p). *)

IMPORT SYSTEM;

CONST
  SPReg = 4;

TYPE
  Proc* = PROCEDURE;

(** Switch: the registers onto this stack and its stack pointer into from, then the stack pointer to and the registers
  stored there; it returns where the coroutine of to called Switch or Launch *)
PROCEDURE Switch*(VAR from: LONGINT; to: LONGINT; p: Proc);
BEGIN
  (* sub rsp, 104; mov [rsp+0..40], rbx, rbp, r12..r15; movsd [rsp+48..96], xmm8..xmm14 *)
  SYSTEM.CODE(68EC8348H); SYSTEM.CODE(241C8948H); SYSTEM.CODE(246C8948H); SYSTEM.CODE(64894C08H);
  SYSTEM.CODE(894C1024H); SYSTEM.CODE(4C18246CH); SYSTEM.CODE(20247489H); SYSTEM.CODE(247C894CH);
  SYSTEM.CODE(0F44F228H); SYSTEM.CODE(30244411H); SYSTEM.CODE(110F44F2H); SYSTEM.CODE(0F238244CH);
  SYSTEM.CODE(54110F44H); SYSTEM.CODE(44F24024H); SYSTEM.CODE(245C110FH); SYSTEM.CODE(0F44F248H);
  SYSTEM.CODE(50246411H); SYSTEM.CODE(110F44F2H); SYSTEM.CODE(0F258246CH); SYSTEM.CODE(74110F44H);
  SYSTEM.CODE(90906024H);
  (* mov [r8], esp; mov esp, r9d; the registers back; add rsp, 104; ret *)
  SYSTEM.CODE(44208941H); SYSTEM.CODE(8B48CC89H); SYSTEM.CODE(8B48241CH); SYSTEM.CODE(4C08246CH);
  SYSTEM.CODE(1024648BH); SYSTEM.CODE(246C8B4CH); SYSTEM.CODE(748B4C18H); SYSTEM.CODE(8B4C2024H);
  SYSTEM.CODE(0F228247CH); SYSTEM.CODE(44100F44H); SYSTEM.CODE(44F23024H); SYSTEM.CODE(244C100FH);
  SYSTEM.CODE(0F44F238H); SYSTEM.CODE(40245410H); SYSTEM.CODE(100F44F2H); SYSTEM.CODE(0F248245CH);
  SYSTEM.CODE(64100F44H); SYSTEM.CODE(44F25024H); SYSTEM.CODE(246C100FH); SYSTEM.CODE(0F44F258H);
  SYSTEM.CODE(60247410H); SYSTEM.CODE(68C48348H); SYSTEM.CODE(909090C3H)
END Switch;

(** Launch: the registers and the stack pointer into from, as Switch, then p on the stack whose top is to; p must not
  return, it ends by switching to another coroutine *)
PROCEDURE Launch*(VAR from: LONGINT; to: LONGINT; p: Proc);
BEGIN
  SYSTEM.CODE(68EC8348H); SYSTEM.CODE(241C8948H); SYSTEM.CODE(246C8948H); SYSTEM.CODE(64894C08H);
  SYSTEM.CODE(894C1024H); SYSTEM.CODE(4C18246CH); SYSTEM.CODE(20247489H); SYSTEM.CODE(247C894CH);
  SYSTEM.CODE(0F44F228H); SYSTEM.CODE(30244411H); SYSTEM.CODE(110F44F2H); SYSTEM.CODE(0F238244CH);
  SYSTEM.CODE(54110F44H); SYSTEM.CODE(44F24024H); SYSTEM.CODE(245C110FH); SYSTEM.CODE(0F44F248H);
  SYSTEM.CODE(50246411H); SYSTEM.CODE(110F44F2H); SYSTEM.CODE(0F258246CH); SYSTEM.CODE(74110F44H);
  SYSTEM.CODE(90906024H);
  (* mov [r8], esp; mov esp, r9d; call r10; ud2 100: trap 100, as HALT(100) *)
  SYSTEM.CODE(44208941H); SYSTEM.CODE(0FF41CC89H); SYSTEM.CODE(640B0FD2H); SYSTEM.CODE(90909000H)
END Launch;

(** the stack pointer *)
PROCEDURE SP*(): LONGINT;
  VAR sp: LONGINT;
BEGIN
  SYSTEM.GETREG(SPReg, sp); RETURN sp
END SP;

END Coroutines0.
