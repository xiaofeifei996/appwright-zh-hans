// Spike 2a: dlopen each re-tagged dylib with RTLD_NOW inside a simulator process
// (`xcrun simctl spawn`), report load + timing, check the in-proc server entry
// point, and count Swift runtimes loaded. Built by scripts/plugin-probe.sh.
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

static double now_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec * 1e3 + ts.tv_nsec / 1e6;
}

int main(int argc, char **argv) {
  int failures = 0;
  for (int i = 1; i < argc; i++) {
    double t0 = now_ms();
    void *h = dlopen(argv[i], RTLD_NOW | RTLD_LOCAL);
    double ms = now_ms() - t0;
    const char *name = strrchr(argv[i], '/') ? strrchr(argv[i], '/') + 1 : argv[i];
    if (!h) {
      failures++;
      printf("FAIL %s (%.1f ms): %s\n", name, ms, dlerror());
      continue;
    }
    printf("ok   %s (%.1f ms)\n", name, ms);
    if (strstr(name, "InProcPluginServer"))
      printf("     swift_inproc_plugins_handle_message = %p\n", dlsym(h, "swift_inproc_plugins_handle_message"));
  }
  int runtimes = 0;
  for (uint32_t i = 0; i < _dyld_image_count(); i++) {
    const char *img = _dyld_get_image_name(i);
    if (strstr(img, "libswiftCore.dylib")) { runtimes++; printf("runtime: %s\n", img); }
  }
  printf("images=%u swiftCore=%d failures=%d\n", _dyld_image_count(), runtimes, failures);
  return failures ? 1 : 0;
}
