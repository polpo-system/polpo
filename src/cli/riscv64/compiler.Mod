MODULE compiler;  (** RISC-V 64: compiler.Compile is the native RISC-V 64 compiler (see rv64compiler) *)
  IMPORT rv64compiler;

  PROCEDURE Compile*;
  BEGIN rv64compiler.Compile
  END Compile;

  PROCEDURE Help*;
  BEGIN rv64compiler.Help
  END Help;

END compiler.
