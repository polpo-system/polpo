MODULE compiler;  (** x86-64: compiler.Compile is the native x86-64 compiler (see x64compiler) *)
  IMPORT x64compiler;

  PROCEDURE Compile*;
  BEGIN x64compiler.Compile
  END Compile;

  PROCEDURE Help*;
  BEGIN x64compiler.Help
  END Help;

END compiler.
