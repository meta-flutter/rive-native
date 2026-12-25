//! Textures of Rive's GPU renderer, for the shell's EGL backends.
//!
//! Three threads:
//!  - Dart's UI thread records drawing and never touches the GPU.
//!  - The render thread is Rive's replay worker.  It owns the only GL context
//!    here, and every GL object is made, used and deleted on it.
//!  - The platform thread registers textures, as the shell asks.
//!
//! None of them waits for the GPU or for the render thread, except Dart when a
//! texture leaves its session: Rive then finishes the frames queued for it.

use crate::pool::{Acquired, Pool};
use crate::sys::{self, *};
use std::collections::HashMap;
use std::ffi::{c_int, c_uint, c_void};
use std::ptr::null_mut;
use std::sync::atomic::{AtomicI64, AtomicPtr, AtomicU64, Ordering::*};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock};

// rive_native_ihs.cpp
extern "C" {
    /// Runs the task on the render thread, after what is queued there.
    fn rive_ihs_rt_post(task: Task, user_data: *mut c_void);
    /// Render thread, with the context current.  False when Rive cannot use it.
    fn rive_ihs_rt_make_render_context(get_proc: GetProc) -> bool;
    fn rive_ihs_renderer_new(host: *const c_void, width: u32, height: u32) -> *mut c_void;
    /// Dart's calls are refused from here on.  Any thread.
    fn rive_ihs_renderer_retire(renderer: *mut c_void);
    /// Render thread, after `retire`.
    fn rive_ihs_renderer_delete(renderer: *mut c_void);
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// Runs a closure once through a C callback.
struct Job(Box<dyn FnOnce() + Send>);
impl Job {
    fn raw(f: impl FnOnce() + Send + 'static) -> *mut c_void {
        Box::into_raw(Box::new(Job(Box::new(f)))).cast()
    }
    unsafe extern "C" fn run(p: *mut c_void) {
        (Box::from_raw(p.cast::<Job>()).0)()
    }
}

pub fn on_render_thread(f: impl FnOnce() + Send + 'static) {
    unsafe { rive_ihs_rt_post(Job::run, Job::raw(f)) }
}

/// False when the engine is not running; the closure is then dropped.
pub fn on_platform_thread(f: impl FnOnce() + Send + 'static) -> bool {
    let Some(ihs) = ihs() else { return false };
    let job = Job::raw(f);
    let queued = unsafe { (ihs.post_platform_task)(Job::run, job) } == IHS_PV_OK;
    if !queued {
        drop(unsafe { Box::from_raw(job.cast::<Job>()) });
    }
    queued
}

/// Keeps the shell from tearing EGL down while GL work runs.
struct Work(&'static Ihs, Registrar);
impl Work {
    fn begin() -> Option<Work> {
        let ihs = ihs()?;
        let registrar = REGISTRAR.load(Acquire);
        (!registrar.is_null() && unsafe { (ihs.begin_work)(registrar) })
            .then_some(Work(ihs, registrar))
    }
}
impl Drop for Work {
    fn drop(&mut self) {
        unsafe { (self.0.end_work)(self.1) }
    }
}

static REGISTRAR: AtomicPtr<c_void> = AtomicPtr::new(null_mut());

fn textures() -> &'static Mutex<HashMap<i64, Arc<Texture>>> {
    static MAP: OnceLock<Mutex<HashMap<i64, Arc<Texture>>>> = OnceLock::new();
    MAP.get_or_init(Default::default)
}

/// A GL sync object, usable from any context of the share group.
#[derive(Clone, Copy)]
struct Fence(Sync);
unsafe impl Send for Fence {}
impl Fence {
    unsafe fn new(gl: &Gl) -> Option<Fence> {
        let s = (gl.fence_sync)(GL_SYNC_GPU_COMMANDS_COMPLETE, 0);
        (!s.is_null()).then_some(Fence(s))
    }
}

#[derive(Default)]
struct Buffer {
    texture: c_uint,
    /// Belongs to the render thread's context.
    fbo: c_uint,
    /// Rive's drawing, to be waited for before sampling.
    drawn: Option<Fence>,
    /// The engine's sampling, to be waited for before drawing again.
    read: Option<Fence>,
}

struct Buffers {
    pool: Pool,
    list: Vec<Buffer>,
}

/// Used on the render thread only; the mutex is never contended.
#[derive(Default)]
struct Target {
    texture: c_uint,
    fbo: c_uint,
    last_frame: Option<Fence>,
}

/// Read by the engine after the surface callback returns, so it stays put.
struct Shown {
    name: c_uint,
    descriptor: SurfaceDescriptor,
}
unsafe impl Send for Shown {}

pub struct Texture {
    width: u32,
    height: u32,
    id: AtomicI64,
    renderer: AtomicPtr<c_void>,
    target: Mutex<Target>,
    buffers: Mutex<Buffers>,
    shown: Mutex<Box<Shown>>,
}

struct Release {
    texture: Arc<Texture>,
    slot: usize,
}

pub static FRAMES_PRESENTED: AtomicU64 = AtomicU64::new(0);
pub static FRAMES_STARVED: AtomicU64 = AtomicU64::new(0);

unsafe fn new_texture(gl: &Gl, w: u32, h: u32) -> Option<(c_uint, c_uint)> {
    let (mut texture, mut fbo) = (0, 0);
    while (gl.get_error)() != 0 {}
    (gl.gen_textures)(1, &mut texture);
    (gl.bind_texture)(GL_TEXTURE_2D, texture);
    (gl.tex_storage_2d)(GL_TEXTURE_2D, 1, GL_RGBA8, w as c_int, h as c_int);
    for (name, value) in [
        (GL_TEXTURE_MIN_FILTER, GL_LINEAR),
        (GL_TEXTURE_MAG_FILTER, GL_LINEAR),
        (GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE),
        (GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE),
    ] {
        (gl.tex_parameteri)(GL_TEXTURE_2D, name, value);
    }
    (gl.bind_texture)(GL_TEXTURE_2D, 0);
    (gl.gen_framebuffers)(1, &mut fbo);
    (gl.bind_framebuffer)(GL_DRAW_FRAMEBUFFER, fbo);
    (gl.framebuffer_texture_2d)(
        GL_DRAW_FRAMEBUFFER,
        GL_COLOR_ATTACHMENT0,
        GL_TEXTURE_2D,
        texture,
        0,
    );
    let whole = (gl.check_framebuffer_status)(GL_DRAW_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE;
    (gl.bind_framebuffer)(GL_DRAW_FRAMEBUFFER, 0);
    if whole && (gl.get_error)() == 0 {
        return Some((texture, fbo));
    }
    (gl.delete_framebuffers)(1, &fbo);
    (gl.delete_textures)(1, &texture);
    eprintln!("rive_native: no GPU memory for a {w}x{h} texture");
    None
}

impl Texture {
    /// What Rive draws into, or 0.  Render thread.
    pub unsafe fn target_name(&self) -> u32 {
        let mut target = lock(&self.target);
        if target.texture == 0 {
            if let Some((t, f)) = gl().and_then(|gl| new_texture(gl, self.width, self.height)) {
                target.texture = t;
                target.fbo = f;
            }
        }
        target.texture
    }

    /// Copies the target into a buffer the engine does not hold, turned the
    /// right way up on the way, and announces it.  Render thread.
    pub unsafe fn present(&self) {
        let Some(gl) = gl() else { return };
        let target = lock(&self.target);
        if target.texture == 0 {
            return;
        }
        let (slot, texture, fbo, read) = {
            let mut guard = lock(&self.buffers);
            let Buffers { pool, list } = &mut *guard;
            let got = pool.acquire(|i| match list[i].read {
                Some(f) => (gl.client_wait_sync)(f.0, 0, 0) != GL_TIMEOUT_EXPIRED,
                None => true,
            });
            let slot = match got {
                Acquired::Slot(i) => i,
                Acquired::New(i) => {
                    list.push(Buffer::default());
                    i
                }
                Acquired::Starved => {
                    FRAMES_STARVED.fetch_add(1, Relaxed);
                    return;
                }
            };
            let b = &mut list[slot];
            // A frame that was replaced before the engine asked for it.
            if let Some(f) = b.drawn.take() {
                (gl.delete_sync)(f.0);
            }
            if b.texture == 0 {
                match new_texture(gl, self.width, self.height) {
                    Some((t, f)) => {
                        b.texture = t;
                        b.fbo = f;
                    }
                    None => {
                        pool.abandon(slot);
                        return;
                    }
                }
            }
            (slot, b.texture, b.fbo, b.read.take())
        };
        debug_assert_ne!(texture, 0);
        if let Some(f) = read {
            (gl.wait_sync)(f.0, 0, GL_TIMEOUT_IGNORED);
            (gl.delete_sync)(f.0);
        }
        let (w, h) = (self.width as c_int, self.height as c_int);
        (gl.disable)(GL_SCISSOR_TEST);
        (gl.bind_framebuffer)(GL_READ_FRAMEBUFFER, target.fbo);
        (gl.bind_framebuffer)(GL_DRAW_FRAMEBUFFER, fbo);
        (gl.blit_framebuffer)(0, 0, w, h, 0, h, w, 0, GL_COLOR_BUFFER_BIT, GL_NEAREST);
        (gl.bind_framebuffer)(GL_READ_FRAMEBUFFER, 0);
        (gl.bind_framebuffer)(GL_DRAW_FRAMEBUFFER, 0);
        let drawn = Fence::new(gl);
        // The engine's context waits for the fence, so it must be on its way.
        (gl.flush)();
        {
            let mut guard = lock(&self.buffers);
            guard.list[slot].drawn = drawn;
            guard.pool.publish(slot);
        }
        FRAMES_PRESENTED.fetch_add(1, Relaxed);
        if let Some(ihs) = ihs() {
            (ihs.mark_frame)(REGISTRAR.load(Acquire), self.id.load(Acquire));
        }
    }

    /// Lets the GPU fall at most one frame behind.  The wait is on the render
    /// thread; Dart sees its replays queue up and skips frames.
    pub unsafe fn pace(&self) {
        let Some(gl) = gl() else { return };
        let mut target = lock(&self.target);
        let previous = std::mem::replace(&mut target.last_frame, Fence::new(gl));
        (gl.flush)();
        if let Some(f) = previous {
            // Well below the 500 ms the shell waits for open work.
            (gl.client_wait_sync)(f.0, 0, 100_000_000);
            (gl.delete_sync)(f.0);
        }
    }

    /// Render thread, once the engine has let everything go.
    unsafe fn delete_gl(&self) {
        let Some(gl) = gl() else { return };
        let mut target = lock(&self.target);
        let mut buffers = lock(&self.buffers);
        for b in buffers.list.drain(..) {
            for f in [b.drawn, b.read].into_iter().flatten() {
                (gl.delete_sync)(f.0);
            }
            (gl.delete_framebuffers)(1, &b.fbo);
            (gl.delete_textures)(1, &b.texture);
        }
        if let Some(f) = target.last_frame.take() {
            (gl.delete_sync)(f.0);
        }
        (gl.delete_framebuffers)(1, &target.fbo);
        (gl.delete_textures)(1, &target.texture);
        *target = Target::default();
    }
}

/// Raster thread, with the engine's context current.
unsafe extern "C" fn surface(_w: usize, _h: usize, user: *mut c_void) -> *const SurfaceDescriptor {
    let texture = &*user.cast::<Texture>();
    let Some(gl) = gl() else { return null_mut() };
    let (slot, name, drawn) = {
        let mut guard = lock(&texture.buffers);
        let Some(taken) = guard.pool.take() else {
            return null_mut();
        };
        let b = &mut guard.list[taken.slot];
        (taken.slot, b.texture, b.drawn.take())
    };
    if let Some(f) = drawn {
        // The GPU waits, this thread does not.
        (gl.wait_sync)(f.0, 0, GL_TIMEOUT_IGNORED);
        (gl.delete_sync)(f.0);
    }
    Arc::increment_strong_count(user.cast::<Texture>());
    let release = Box::new(Release {
        texture: Arc::from_raw(user.cast::<Texture>()),
        slot,
    });
    let mut shown = lock(&texture.shown);
    shown.name = name;
    shown.descriptor.handle = (&raw mut shown.name).cast();
    shown.descriptor.release_context = Box::into_raw(release).cast();
    &raw const shown.descriptor
}

/// An engine thread, for each time a buffer was handed over.
unsafe extern "C" fn released(p: *mut c_void) {
    let Release { texture, slot } = *Box::from_raw(p.cast::<Release>());
    let read = match (sys::egl(), gl()) {
        (Some(egl), Some(gl)) if !(egl.current_context)().is_null() => Fence::new(gl),
        _ => None,
    };
    let (present, old) = {
        let mut guard = lock(&texture.buffers);
        let state = guard.pool.release(slot);
        let old = std::mem::replace(&mut guard.list[slot].read, read);
        (state.present, old)
    };
    if let (Some(f), Some(gl)) = (old, gl()) {
        (gl.delete_sync)(f.0);
    }
    if present {
        on_render_thread(move || {
            if let Some(_work) = Work::begin() {
                texture.present();
            }
        });
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(i64)]
pub enum Status {
    Ok = 0,
    /// Not in ivi-homescreen, or in one that is too old.
    NoHost = 1,
    /// The shell does not render with EGL.
    NoEgl = 2,
    /// EGL or Rive refused the GPU context.
    NoContext = 3,
    NoTexture = 4,
}

struct SendPtr(*mut c_void);
unsafe impl Send for SendPtr {}

/// Makes the render context, once.  `done` runs on any thread.
pub fn start(done: impl FnOnce(Status) + Send + 'static) {
    if ihs().is_none() || egl().is_none() || gl().is_none() {
        return done(Status::NoHost);
    }
    let done = Arc::new(Mutex::new(Some(done)));
    let reply = {
        let done = done.clone();
        move |s| {
            if let Some(f) = lock(&done).take() {
                f(s)
            }
        }
    };
    let again = reply.clone();
    let queued = on_platform_thread(move || unsafe {
        static STARTED: Mutex<Option<Status>> = Mutex::new(None);
        // A hot restart: the old isolate's textures are nobody's now.
        remove_all();
        let known = *lock(&STARTED);
        if let Some(status) = known {
            return reply(status);
        }
        let (Some(ihs), Some(egl)) = (ihs(), egl()) else {
            return reply(Status::NoHost);
        };
        REGISTRAR.store((ihs.texture_registrar)(), Release);
        let mut info = EglInfo {
            struct_size: std::mem::size_of::<EglInfo>(),
            display: null_mut(),
            context: null_mut(),
            config: null_mut(),
            gbm_device: null_mut(),
        };
        if (ihs.egl_context)(&mut info) != IHS_PV_OK
            || info.context.is_null()
            || REGISTRAR.load(Acquire).is_null()
        {
            return reply(Status::NoEgl);
        }
        // Drivers answer with the newest version that is compatible with 3.0.
        let attribs = [EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE];
        let context =
            (egl.create_context)(info.display, info.config, info.context, attribs.as_ptr());
        if context.is_null() {
            eprintln!(
                "rive_native: eglCreateContext failed: {:#x}",
                (egl.get_error)()
            );
            return reply(Status::NoContext);
        }
        let (display, context) = (SendPtr(info.display), SendPtr(context));
        on_render_thread(move || {
            let (display, context) = (display, context);
            let Some(_work) = Work::begin() else {
                return reply(Status::NoContext);
            };
            // Stays current: this thread has no other.
            let current = (egl.make_current)(display.0, null_mut(), null_mut(), context.0) != 0;
            if !current {
                eprintln!(
                    "rive_native: eglMakeCurrent failed: {:#x}",
                    (egl.get_error)()
                );
            }
            let ok = current && rive_ihs_rt_make_render_context(egl.get_proc_address);
            let status = if ok { Status::Ok } else { Status::NoContext };
            *lock(&STARTED) = Some(status);
            reply(status);
        });
    });
    if !queued {
        again(Status::NoHost);
    }
}

/// `done` gets the texture id and the renderer for Dart.  It answers whether
/// anyone took them.
pub fn create(
    width: u32,
    height: u32,
    done: impl FnOnce(Status, i64, *mut c_void) -> bool + Send + 'static,
) {
    let done = Arc::new(Mutex::new(Some(done)));
    let again = done.clone();
    let queued = on_platform_thread(move || unsafe {
        let Some(done) = lock(&done).take() else {
            return;
        };
        let Some(ihs) = ihs() else {
            done(Status::NoHost, -1, null_mut());
            return;
        };
        if width == 0 || height == 0 || width > 16384 || height > 16384 {
            done(Status::NoTexture, -1, null_mut());
            return;
        }
        let texture = Arc::new(Texture {
            width,
            height,
            id: AtomicI64::new(-1),
            renderer: AtomicPtr::new(null_mut()),
            target: Default::default(),
            buffers: Mutex::new(Buffers {
                pool: Pool::default(),
                list: Vec::new(),
            }),
            shown: Mutex::new(Box::new(Shown {
                name: 0,
                descriptor: SurfaceDescriptor {
                    struct_size: std::mem::size_of::<SurfaceDescriptor>(),
                    handle: null_mut(),
                    width: width as usize,
                    height: height as usize,
                    visible_width: width as usize,
                    visible_height: height as usize,
                    format: PIXEL_FORMAT_RGBA8888,
                    release_callback: Some(released),
                    release_context: null_mut(),
                },
            })),
        });
        // Given back when the shell reports the texture unregistered.
        let user = Arc::into_raw(texture.clone());
        let info = TextureInfo {
            texture_type: GPU_SURFACE_TEXTURE,
            gpu_surface: SurfaceConfig {
                struct_size: std::mem::size_of::<SurfaceConfig>(),
                surface_type: SURFACE_GL_TEXTURE_PER_FRAME,
                callback: surface,
                user_data: user.cast_mut().cast(),
            },
        };
        let id = (ihs.register)(REGISTRAR.load(Acquire), &info);
        if id < 0 {
            drop(Arc::from_raw(user));
            done(Status::NoTexture, -1, null_mut());
            return;
        }
        texture.id.store(id, Release);
        let renderer = rive_ihs_renderer_new(user.cast(), width, height);
        texture.renderer.store(renderer, Release);
        lock(textures()).insert(id, texture);
        if !done(Status::Ok, id, renderer) {
            remove_now(id);
        }
    });
    if !queued {
        if let Some(done) = lock(&again).take() {
            done(Status::NoHost, -1, null_mut());
        }
    }
}

pub fn remove(id: i64) {
    on_platform_thread(move || unsafe { remove_now(id) });
}

unsafe fn remove_all() {
    let ids: Vec<i64> = lock(textures()).keys().copied().collect();
    for id in ids {
        remove_now(id);
    }
}

/// Platform thread.
unsafe fn remove_now(id: i64) {
    let Some(texture) = lock(textures()).remove(&id) else {
        return;
    };
    let Some(ihs) = ihs() else { return };
    rive_ihs_renderer_retire(texture.renderer.load(Acquire));
    let user = Arc::as_ptr(&texture).cast_mut().cast();
    (ihs.unregister)(REGISTRAR.load(Acquire), id, Some(unregistered), user);
}

/// Any engine thread, once no frame of the texture is in use.
unsafe extern "C" fn unregistered(user: *mut c_void) {
    // The reference the registration held.
    let texture = Arc::from_raw(user.cast::<Texture>());
    // Behind the frames still queued for it.
    on_render_thread(move || {
        // During shutdown the context may be gone; the process is ending.
        if let Some(_work) = Work::begin() {
            rive_ihs_renderer_delete(texture.renderer.swap(null_mut(), AcqRel));
            texture.delete_gl();
        }
    });
}

// ---- Called by rive_native_ihs.cpp, on the render thread ----

/// Runs `frame`, unless the shell is shutting down.
#[no_mangle]
unsafe extern "C" fn rive_ihs_with_work(frame: Task, user_data: *mut c_void) {
    if let Some(_work) = Work::begin() {
        frame(user_data);
    }
}

#[no_mangle]
unsafe extern "C" fn rive_ihs_target(host: *const c_void) -> u32 {
    (*host.cast::<Texture>()).target_name()
}

#[no_mangle]
unsafe extern "C" fn rive_ihs_present(host: *const c_void) {
    let texture = &*host.cast::<Texture>();
    texture.present();
    texture.pace();
}
