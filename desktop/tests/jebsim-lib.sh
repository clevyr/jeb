#!/bin/sh
# Builds the JebSim library for a test runner. Source it (". jebsim-lib.sh"): it runs desktop/src/JebSim/build.sh for the
# host architecture and sets JEBSIM_MODDIR to the folder holding libJebSim.a and JebSim.swiftmodule, for -I and -L.
# Returns non-zero (after printing the compiler output) when the module does not build.
_jl_root=$(cd "$(dirname "${BASH_SOURCE:-$0}")/../.." && pwd)
[ -n "${JEBSIM_ROOT:-}" ] && _jl_root=$JEBSIM_ROOT
jebsim_build() {
  sh "$_jl_root/desktop/src/JebSim/build.sh" || return 1
  JEBSIM_MODDIR="${JEB_SIM_BUILD:-$_jl_root/desktop/src/.build/jebsim}/native"
  export JEBSIM_MODDIR
}
