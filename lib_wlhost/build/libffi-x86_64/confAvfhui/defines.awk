BEGIN {
D["PACKAGE_NAME"]=" \"libffi\""
D["PACKAGE_TARNAME"]=" \"libffi\""
D["PACKAGE_VERSION"]=" \"3.4.6\""
D["PACKAGE_STRING"]=" \"libffi 3.4.6\""
D["PACKAGE_BUGREPORT"]=" \"http://github.com/libffi/libffi/issues\""
D["PACKAGE_URL"]=" \"\""
D["PACKAGE"]=" \"libffi\""
D["VERSION"]=" \"3.4.6\""
D["HAVE_STDIO_H"]=" 1"
D["HAVE_STDLIB_H"]=" 1"
D["HAVE_STRING_H"]=" 1"
D["HAVE_INTTYPES_H"]=" 1"
D["HAVE_STDINT_H"]=" 1"
D["HAVE_STRINGS_H"]=" 1"
D["HAVE_SYS_STAT_H"]=" 1"
D["HAVE_SYS_TYPES_H"]=" 1"
D["HAVE_UNISTD_H"]=" 1"
D["STDC_HEADERS"]=" 1"
D["HAVE_DLFCN_H"]=" 1"
D["LT_OBJDIR"]=" \".libs/\""
D["SIZEOF_SIZE_T"]=" 8"
D["HAVE_MEMFD_CREATE"]=" 1"
D["HAVE_MEMCPY"]=" 1"
D["HAVE_ALLOCA_H"]=" 1"
D["SIZEOF_DOUBLE"]=" 8"
D["SIZEOF_LONG_DOUBLE"]=" 16"
D["HAVE_LONG_DOUBLE"]=" 1"
D["HAVE_AS_CFI_PSEUDO_OP"]=" 1"
D["HAVE_AS_X86_PCREL"]=" 1"
D["HAVE_AS_X86_64_UNWIND_SECTION_TYPE"]=" 1"
D["HAVE_RO_EH_FRAME"]=" 1"
D["EH_FRAME_FLAGS"]=" \"a\""
D["HAVE_HIDDEN_VISIBILITY_ATTRIBUTE"]=" 1"
D["FFI_EXEC_STATIC_TRAMP"]=" 1"
  for (key in D) D_is_set[key] = 1
  FS = ""
}
/^[\t ]*#[\t ]*(define|undef)[\t ]+[_abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ][_abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789]*([\t (]|$)/ {
  line = $ 0
  split(line, arg, " ")
  if (arg[1] == "#") {
    defundef = arg[2]
    mac1 = arg[3]
  } else {
    defundef = substr(arg[1], 2)
    mac1 = arg[2]
  }
  split(mac1, mac2, "(") #)
  macro = mac2[1]
  prefix = substr(line, 1, index(line, defundef) - 1)
  if (D_is_set[macro]) {
    # Preserve the white space surrounding the "#".
    print prefix "define", macro P[macro] D[macro]
    next
  } else {
    # Replace #undef with comments.  This is necessary, for example,
    # in the case of _POSIX_SOURCE, which is predefined and required
    # on some systems where configure will not decide to define it.
    if (defundef == "undef") {
      print "/*", prefix defundef, macro, "*/"
      next
    }
  }
}
{ print }
