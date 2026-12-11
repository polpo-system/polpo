MODULE x64compiler;  (** command-line x86-64 compiler (32-bit addresses), see rcompiler *)
  IMPORT rcompiler;

  PROCEDURE Compile*;
  BEGIN
    rcompiler.SetTarget("AMD64", "YOPV", "amd64", rcompiler.amd64tag); rcompiler.CompileTarget
  END Compile;

  PROCEDURE Help*;
  BEGIN rcompiler.Help
  END Help;

END x64compiler.
