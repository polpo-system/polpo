MODULE Coroutines0;	(** polpo: the change of stacks under Coroutines, x86 *)

(* The compiler keeps no values in registers from one statement to the next, so all a waiting coroutine needs is its
	frame pointer: Switch and Launch store theirs, and the epilogue of Switch (MOV ESP, EBP; POP EBP; RET 12) returns
	through the frame it was given. The two have the same parameters, so that a frame stored by Launch can be returned
	through by Switch. *)

IMPORT SYSTEM;

TYPE
	Proc* = PROCEDURE;

(** Switch: the frame pointer of this call into from, then return through the frame stored in to *)
PROCEDURE Switch*(VAR from: LONGINT; to: LONGINT; p: Proc);
CODE {SYSTEM.i386}
	MOV EAX, from[EBP]
	MOV [EAX], EBP
	MOV EBP, to[EBP]
END Switch;

(** Launch: the frame pointer of this call into from, as Switch, then p on the stack whose top is to; p must not
	return, it ends by switching to another coroutine *)
PROCEDURE Launch*(VAR from: LONGINT; to: LONGINT; p: Proc);
CODE {SYSTEM.i386}
	MOV EAX, from[EBP]
	MOV [EAX], EBP
	MOV ECX, p[EBP]
	MOV ESP, to[EBP]
	CALL ECX
	PUSH 100
	INT 3
END Launch;

(** the stack pointer *)
PROCEDURE SP*(): LONGINT;
	VAR sp: LONGINT;
BEGIN
	SYSTEM.GETREG(SYSTEM.ESP, sp); RETURN sp
END SP;

END Coroutines0.
