// ondeviceswift P-11: resolves an agent step's element (`[n]` id + expected label) against the guest's fresh walk.
// Plain C and allocation-free so the guest (GuestAct.m) and the macOS tests share it.
#ifndef OSW_RESOLVE_H
#define OSW_RESOLVE_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/// The id names an element, but its label changed and no single element carries the expected one.
#define OSW_RESOLVE_STALE (-1)
/// Neither the id nor the label names any element.
#define OSW_RESOLVE_NOT_FOUND (-2)

/// The index to act on in `labels` (the cleaned labels in walk order; a NULL or empty entry never matches), or one of
/// the codes above. With a NULL `label` the id alone decides. Otherwise: the label at `id` matches → `id`; else exactly
/// one element carries `label` → that index; else `STALE` when `id` exists and `NOT_FOUND` when it doesn't. An empty
/// `label` never matches anything.
int osw_resolve(const char *const *labels, size_t count, int id, const char *label);

#ifdef __cplusplus
}
#endif

#endif
