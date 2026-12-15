// ondeviceswift P-11: see osw_resolve.h.
#include "osw_resolve.h"
#include <string.h>

static int osw_label_matches(const char *candidate, const char *label) {
    return candidate != NULL && candidate[0] != '\0' && label[0] != '\0' && strcmp(candidate, label) == 0;
}

int osw_resolve(const char *const *labels, size_t count, int id, const char *label) {
    int idExists = id >= 0 && (size_t)id < count && labels != NULL;
    if (label == NULL) return idExists ? id : OSW_RESOLVE_NOT_FOUND;
    if (idExists && osw_label_matches(labels[id], label)) return id;

    int found = OSW_RESOLVE_NOT_FOUND;
    size_t matches = 0;
    for (size_t i = 0; labels != NULL && i < count; i++) {
        if (!osw_label_matches(labels[i], label)) continue;
        if (++matches > 1) break;
        found = (int)i;
    }
    if (matches == 1) return found;
    return idExists ? OSW_RESOLVE_STALE : OSW_RESOLVE_NOT_FOUND;
}
