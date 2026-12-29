// The native window delivers URI lists on its event thread. Blood takes them
// after polling, including any Finder open events received during startup.
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <time.h>
static unsigned char ink_uris[65537];
static size_t ink_len;
static int ink_fd = -1;
static time_t ink_deadline;

int ink_drop(void *data, size_t n) {
  if (ink_fd >= 0 || !n || n >= sizeof ink_uris - ink_len) return 0;
  memcpy(ink_uris + ink_len, data, n);
  ink_len += n;
  if (ink_uris[ink_len - 1] != '\n') ink_uris[ink_len++] = '\n';
  return 1;
}

void ink_drop_pipe(int fd) {
  if (ink_fd >= 0 || ink_len) { close(fd); return; }
  ink_fd = fd;
  ink_deadline = time(NULL) + 3;
}

uint64_t ink_take_drop(void *out, size_t capacity) {
  while (ink_fd >= 0) {
    ssize_t n = read(ink_fd, ink_uris + ink_len, sizeof ink_uris - ink_len);
    if (n > 0) {
      ink_len += n;
      if (ink_len < sizeof ink_uris) continue;
    }
    if (n < 0 && errno == EAGAIN && time(NULL) < ink_deadline) return 0;
    if (n != 0) ink_len = 0;
    close(ink_fd);
    ink_fd = -1;
  }
  size_t n = ink_len;
  if (!capacity) return n;
  if (n > capacity) return 0;
  memcpy(out, ink_uris, n);
  ink_len = 0;
  return n;
}
