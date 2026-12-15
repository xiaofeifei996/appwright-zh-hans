// libMacroOSCompat.dylib: re-exports the OS libswiftCore (linked with
// -reexport_library) and adds the one libswiftCore entry point that Xcode's
// zippered macOS host swift-syntax dylibs import but iOS's libswiftCore lacks.
// Retagged dylibs that import it bind libswiftCore through this dylib instead
// (scripts/retag-plugins.sh), so there is still exactly one Swift runtime.
#include <stdbool.h>
#include <stdint.h>

#define SWIFTCALL __attribute__((swiftcall))
#define EXPORT __attribute__((visibility("default")))

// Swift._stdlib_isOSVersionAtLeast(_:_:_:) -> Builtin.Int1 (exported on iOS).
extern SWIFTCALL bool stdlib_isOSVersionAtLeast(intptr_t major, intptr_t minor, intptr_t patch)
    __asm("_$ss26_stdlib_isOSVersionAtLeastyBi1_Bw_BwBwtF");

// Swift._stdlib_isOSVersionAtLeastOrVariantVersionAtLeast(_:_:_:_:_:_:) -> Builtin.Int1.
// The primary triple is a macOS version; the variant triple is the iOS-family
// (macCatalyst) version, which is the one that means something on iOS. Matches
// stdlib/public/core/Availability.swift, including the 9999 "always" sentinel.
EXPORT SWIFTCALL bool stdlib_isOSVersionAtLeastOrVariantVersionAtLeast(
    intptr_t major, intptr_t minor, intptr_t patch,
    intptr_t variantMajor, intptr_t variantMinor, intptr_t variantPatch)
    __asm("_$ss042_stdlib_isOSVersionAtLeastOrVariantVersiondE0yBi1_Bw_BwBwBwBwBwtF");

bool stdlib_isOSVersionAtLeastOrVariantVersionAtLeast(
    intptr_t major, intptr_t minor, intptr_t patch,
    intptr_t variantMajor, intptr_t variantMinor, intptr_t variantPatch) {
  if (major == 9999) return true;
  if (variantMajor == 0) return stdlib_isOSVersionAtLeast(major, minor, patch);
  return stdlib_isOSVersionAtLeast(variantMajor, variantMinor, variantPatch);
}
