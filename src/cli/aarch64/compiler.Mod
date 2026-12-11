MODULE compiler;  (** AArch64: compiler.Compile is the native AArch64 compiler (see a64compiler) *)
  IMPORT a64compiler;

  PROCEDURE Compile*;
  BEGIN a64compiler.Compile
  END Compile;

  PROCEDURE Help*;
  BEGIN a64compiler.Help
  END Help;

END compiler.
