#include "CRemoveFile.h"
#include <stddef.h>
#include <removefile.h>

// Some macOS SDKs do not expose removefile.h through Swift's Darwin module.
int supurgec_remove_directory_at(int parent_fd, const char *name) {
    return removefileat(parent_fd, name, NULL, REMOVEFILE_RECURSIVE);
}
