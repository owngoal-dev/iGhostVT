#ifndef IGHOSTVT_TMUX_CONTROL_H
#define IGHOSTVT_TMUX_CONTROL_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct IGVTmInput IGVTmInput;

enum {
    IGVTmScreen = 1,
    IGVTmReply,
    IGVTmAttached,
    IGVTmWindowsChanged,
    IGVTmExited,
    IGVTmPaused,
    IGVTmDiagnostic,
};

typedef struct {
    uint32_t kind;
    uint64_t id;
    int64_t flags;
    bool failed;
    const uint8_t *bytes;
    size_t length;
} IGVTmEvent;

IGVTmInput *igvtm_create(void);
void igvtm_destroy(IGVTmInput *input);
/* Returns false if a protocol line or command reply exceeded its byte limit. */
bool igvtm_feed(IGVTmInput *input, const uint8_t *bytes, size_t length);
/* Payload remains valid until the next call on this parser. */
bool igvtm_next(IGVTmInput *input, IGVTmEvent *event);

#endif
