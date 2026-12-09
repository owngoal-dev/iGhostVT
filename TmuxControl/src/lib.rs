// The vendored parser also exposes a layout grammar. iGhostVT asks tmux
// directly for pane rectangles, which reflect the visible (including zoomed) layout.
#[allow(dead_code)]
mod tmux_cc;

use std::collections::VecDeque;
use std::slice;
use tmux_cc::{Event, Parser};

const SCREEN: u32 = 1;
const REPLY: u32 = 2;
const ATTACHED: u32 = 3;
const WINDOWS_CHANGED: u32 = 4;
const EXITED: u32 = 5;
const PAUSED: u32 = 6;
const DIAGNOSTIC: u32 = 7;
const MAX_LINE_BYTES: usize = 1024 * 1024;
const MAX_REPLY_BYTES: usize = 4 * 1024 * 1024;

#[repr(C)]
pub struct IGVTmEvent {
    kind: u32,
    id: u64,
    flags: i64,
    failed: bool,
    bytes: *const u8,
    length: usize,
}

pub struct IGVTmInput {
    parser: Parser,
    line_bytes: usize,
    events: VecDeque<Event>,
    payload: Vec<u8>,
}

impl IGVTmInput {
    fn feed(&mut self, bytes: &[u8]) -> bool {
        for &byte in bytes {
            if byte == b'\n' {
                self.line_bytes = 0;
            } else {
                self.line_bytes += 1;
                if self.line_bytes > MAX_LINE_BYTES {
                    return false;
                }
            }
            if let Ok(Some(event)) = self.parser.advance_byte(byte) {
                self.events.push_back(event);
            }
            if self.parser.guarded_output_len() > MAX_REPLY_BYTES {
                return false;
            }
        }
        true
    }

    fn next(&mut self) -> Option<IGVTmEvent> {
        while let Some(event) = self.events.pop_front() {
            let mut id = 0;
            let mut flags = 0;
            let mut failed = false;
            let (kind, payload) = match event {
                Event::Output { pane, text } | Event::ExtendedOutput { pane, text } => {
                    id = pane;
                    (SCREEN, text)
                }
                Event::Guarded(reply) => {
                    id = reply.number;
                    flags = reply.flags;
                    failed = reply.error;
                    (REPLY, reply.output.into_bytes())
                }
                Event::SessionChanged { session, name } => {
                    id = session;
                    (ATTACHED, name.into_bytes())
                }
                Event::LayoutChange { window, .. } => {
                    id = window;
                    flags = 1;
                    (WINDOWS_CHANGED, Vec::new())
                }
                Event::SessionWindowChanged { .. }
                | Event::WindowAdd { .. }
                | Event::WindowClose { .. }
                | Event::WindowRenamed { .. }
                | Event::WindowPaneChanged { .. } => (WINDOWS_CHANGED, Vec::new()),
                Event::Exit { reason } => (EXITED, reason.unwrap_or_default().into_bytes()),
                Event::Diagnostic(text) => (DIAGNOSTIC, text.into_bytes()),
                Event::Pause { pane } => {
                    id = pane;
                    (PAUSED, Vec::new())
                }
                _ => continue,
            };
            self.payload = payload;
            return Some(IGVTmEvent {
                kind,
                id,
                flags,
                failed,
                bytes: self.payload.as_ptr(),
                length: self.payload.len(),
            });
        }
        None
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn igvtm_create() -> *mut IGVTmInput {
    Box::into_raw(Box::new(IGVTmInput {
        parser: Parser::new(),
        line_bytes: 0,
        events: VecDeque::new(),
        payload: Vec::new(),
    }))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn igvtm_destroy(input: *mut IGVTmInput) {
    if !input.is_null() {
        drop(unsafe { Box::from_raw(input) });
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn igvtm_feed(input: *mut IGVTmInput, bytes: *const u8, length: usize) -> bool {
    let Some(input) = (unsafe { input.as_mut() }) else {
        return false;
    };
    if length == 0 {
        return true;
    }
    if bytes.is_null() {
        return false;
    }
    input.feed(unsafe { slice::from_raw_parts(bytes, length) })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn igvtm_next(input: *mut IGVTmInput, event: *mut IGVTmEvent) -> bool {
    let (Some(input), Some(event)) = (unsafe { (input.as_mut(), event.as_mut()) }) else {
        return false;
    };
    if let Some(next) = input.next() {
        *event = next;
        return true;
    }
    false
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn split_byte_stream_and_guarded_reply() {
        let input = igvtm_create();
        let mut event = IGVTmEvent {
            kind: 0, id: 0, flags: 0, failed: false, bytes: std::ptr::null(), length: 0,
        };
        let stream = b"%session-changed $1 demo\\name\r\n%unknown event\n%extended-output %42 5 new-field : \\033[0m\xe4\xb8\xad\xff\n%begin 1 2 1\n%end 1 99 1\n%error 1 2 1\n";
        unsafe {
            for byte in stream {
                assert!(igvtm_feed(input, byte, 1));
            }
            assert!(igvtm_next(input, &mut event));
            assert_eq!(event.kind, ATTACHED);
            assert!(igvtm_next(input, &mut event));
            assert_eq!((event.kind, event.id), (SCREEN, 42));
            assert_eq!(
                slice::from_raw_parts(event.bytes, event.length),
                b"\x1b[0m\xe4\xb8\xad\xff",
            );
            assert!(igvtm_next(input, &mut event));
            assert_eq!((event.kind, event.flags, event.failed), (REPLY, 1, true));
            assert_eq!(
                slice::from_raw_parts(event.bytes, event.length),
                b"%end 1 99 1\n",
            );
            assert!(!igvtm_next(input, &mut event));
            igvtm_destroy(input);
        }
    }
}
