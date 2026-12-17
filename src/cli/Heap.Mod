MODULE Heap;  (** the part of voc's Heap that the modules shared with voc use *)

(* InstallTermHandler has the name and parameters of voc's (src/runtime/Heap.Mod), so that such modules compile
  unchanged. The handler is called when the program ends, as the termination handler of its module
  (Kernel.InstallTermHandler: one for each module), and also when a command is stopped in the shell or the desktop
  (Oberon0.OnStop), where the program goes on: crt gives the terminal its settings back then. *)

IMPORT SYSTEM, Kernel, Oberon0;

TYPE
  Command* = PROCEDURE;

(** handler is called when the program ends or the command is stopped; FALSE if handler is NIL *)
PROCEDURE InstallTermHandler*(handler: Command): BOOLEAN;
BEGIN
  IF handler = NIL THEN RETURN FALSE END;
  Kernel.InstallTermHandler(SYSTEM.VAL(Kernel.Proc, handler)); Oberon0.OnStop(SYSTEM.VAL(Oberon0.Cleanup, handler));
  RETURN TRUE
END InstallTermHandler;

END Heap.
