// XDND 5, one Sanguine window. A URI list is a copy, never a move.
extern int ink_drop(void *, size_t);
static struct {
  xcb_window_t source;
  xcb_atom_t enter, leave, position, status, drop, finished, selection, copy,
      types, uri, prop;
  bool accepted, waiting;
} xd;

static void ink_x11_init(LinuxShell *s) {
  xcb_connection_t *c = s->xcb;
  xd.enter = intern(c, "XdndEnter");
  xd.leave = intern(c, "XdndLeave");
  xd.position = intern(c, "XdndPosition");
  xd.status = intern(c, "XdndStatus");
  xd.drop = intern(c, "XdndDrop");
  xd.finished = intern(c, "XdndFinished");
  xd.selection = intern(c, "XdndSelection");
  xd.copy = intern(c, "XdndActionCopy");
  xd.types = intern(c, "XdndTypeList");
  xd.uri = intern(c, "text/uri-list");
  xd.prop = intern(c, "SANGUINE_DROP");
  const uint32_t version = 5;
  xcb_change_property(c, XCB_PROP_MODE_REPLACE, s->xwin, intern(c, "XdndAware"),
                      XCB_ATOM_ATOM, 32, 1, &version);
}

static void ink_x11_reply(LinuxShell *s, xcb_atom_t type, bool ok) {
  xcb_client_message_event_t e = {.response_type = XCB_CLIENT_MESSAGE,
                                  .format = 32,
                                  .window = xd.source,
                                  .type = type};
  e.data.data32[0] = s->xwin;
  e.data.data32[1] = (ok ? 1u : 0u) | (type == xd.status ? 2u : 0u);
  e.data.data32[type == xd.status ? 4 : 2] = ok ? xd.copy : XCB_ATOM_NONE;
  xcb_send_event(s->xcb, 0, xd.source, XCB_EVENT_MASK_NO_EVENT,
                 (const char *)&e);
  xcb_flush(s->xcb);
}

static void ink_x11_message(LinuxShell *s,
                            const xcb_client_message_event_t *e) {
  const uint32_t *data = e->data.data32;
  if (e->window != s->xwin || e->format != 32 || !data[0])
    return;
  if (e->type == xd.enter) {
    xd.source = data[0];
    xd.accepted = false;
    xd.waiting = false;
    if (data[1] & 1u) {
      xcb_get_property_reply_t *r = xcb_get_property_reply(
          s->xcb,
          xcb_get_property(s->xcb, 0, xd.source, xd.types, XCB_ATOM_ATOM, 0,
                           256),
          NULL);
      if (r && r->format == 32 && r->type == XCB_ATOM_ATOM) {
        const xcb_atom_t *types = xcb_get_property_value(r);
        for (uint32_t i = 0; i < r->value_len; i++)
          if (types[i] == xd.uri)
            xd.accepted = true;
      }
      free(r);
    } else
      xd.accepted = data[2] == xd.uri || data[3] == xd.uri || data[4] == xd.uri;
  } else if (data[0] == xd.source) {
    if (e->type == xd.leave)
      xd.source = 0;
    if (e->type == xd.position)
      ink_x11_reply(s, xd.status, xd.accepted);
    if (e->type == xd.drop) {
      if (!xd.accepted) {
        ink_x11_reply(s, xd.finished, false);
        return;
      }
      xd.waiting = true;
      xcb_convert_selection(s->xcb, s->xwin, xd.selection, xd.uri, xd.prop,
                            data[2]);
      xcb_flush(s->xcb);
    }
  }
}

static void ink_x11_selection(LinuxShell *s,
                              const xcb_selection_notify_event_t *e) {
  if (!xd.waiting || !xd.source || e->requestor != s->xwin ||
      e->selection != xd.selection || e->target != xd.uri)
    return;
  xd.waiting = false;
  xcb_get_property_reply_t *r = NULL;
  if (e->property == xd.prop)
    r = xcb_get_property_reply(
        s->xcb, xcb_get_property(s->xcb, 1, s->xwin, xd.prop, xd.uri, 0, 16384),
        NULL);
  bool ok = r && r->type == xd.uri && r->format == 8 && !r->bytes_after &&
            ink_drop(xcb_get_property_value(r), r->value_len);
  free(r);
  ink_x11_reply(s, xd.finished, ok);
  xd.source = 0;
}
