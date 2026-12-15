// ondeviceswift P-11: see osw_logfilter.h.
#include "osw_logfilter.h"
#include <string.h>

/// Matched exactly, never as prefixes: a guest's own subsystem may start with any of them.
static const char *const kHostSubsystems[] = {"studio.blackpaw.appwright", "com.kdt.livecontainer"};
static const char *const kNSLogSenders[] = {"Foundation", "CoreFoundation"};

int osw_log_entry_kept(const char *subsystem, const char *sender) {
    if (subsystem == NULL || subsystem[0] == '\0') {
        if (sender == NULL) return 1;
        for (size_t i = 0; i < sizeof(kNSLogSenders) / sizeof(*kNSLogSenders); i++) {
            if (strcmp(sender, kNSLogSenders[i]) == 0) return 0;
        }
        return 1;
    }
    if (strncmp(subsystem, "com.apple.", strlen("com.apple.")) == 0) return 0;
    for (size_t i = 0; i < sizeof(kHostSubsystems) / sizeof(*kHostSubsystems); i++) {
        if (strcmp(subsystem, kHostSubsystems[i]) == 0) return 0;
    }
    return 1;
}
