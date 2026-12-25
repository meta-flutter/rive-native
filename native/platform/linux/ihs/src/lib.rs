//! Hosts Rive's GPU renderer in ivi-homescreen, in place of the GTK plugin.
//!
//! Dart calls the four `riveIhs*` functions where it would use the
//! `rive_native` method channel.  Answers come through a port, so none of
//! them blocks the UI thread, and an answer to an isolate that has gone is
//! dropped.

mod host;
mod pool;
mod sys;

use host::Status;
use std::sync::atomic::Ordering::Relaxed;
use sys::{post_reply, PostCObject};

/// True where this library can host Rive: in a shell with the functions it
/// needs.  Elsewhere Dart keeps to the method channel.
#[no_mangle]
pub extern "C" fn riveIhsAvailable() -> bool {
    sys::ihs().is_some() && sys::egl().is_some()
}

/// Replies `[status, 0, 0]`.
///
/// # Safety
/// `post` is Dart's `NativeApi.postCObject`.
#[no_mangle]
pub unsafe extern "C" fn riveIhsStart(post: PostCObject, port: i64) {
    host::start(move |status| {
        post_reply(post, port, [status as i64, 0, 0]);
    });
}

/// Replies `[status, texture id, renderer]`.
///
/// # Safety
/// As `riveIhsStart`.
#[no_mangle]
pub unsafe extern "C" fn riveIhsCreateTexture(
    post: PostCObject,
    port: i64,
    width: u32,
    height: u32,
) {
    host::create(width, height, move |status: Status, id, renderer| {
        post_reply(post, port, [status as i64, id, renderer as i64])
    });
}

#[no_mangle]
pub extern "C" fn riveIhsRemoveTexture(id: i64) {
    host::remove(id);
}

/// Frames handed to the engine, or frames that had to wait for a buffer.
#[no_mangle]
pub extern "C" fn riveIhsFrameCount(starved: bool) -> u64 {
    if starved {
        host::FRAMES_STARVED.load(Relaxed)
    } else {
        host::FRAMES_PRESENTED.load(Relaxed)
    }
}
