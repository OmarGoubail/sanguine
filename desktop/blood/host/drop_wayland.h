extern void ink_drop_pipe(int);
static void wl_clip_dd_drop(void *d, struct wl_data_device *dev) {
  WlClipState *cs = d;
  if (!cs || !cs->dnd_offer || !cs->ink_uri)
    return;
  int fds[2];
  if (pipe(fds) == 0) {
    fcntl(fds[0], F_SETFL, O_NONBLOCK);
    fcntl(fds[0], F_SETFD, FD_CLOEXEC);
    fcntl(fds[1], F_SETFD, FD_CLOEXEC);
    wl_data_offer_receive(cs->dnd_offer, "text/uri-list", fds[1]);
    close(fds[1]);
    ink_drop_pipe(fds[0]);
    if (cs->mgr_ver >= 3)
      wl_data_offer_finish(cs->dnd_offer);
  }
  wl_clip_dd_leave(d, dev);
}
