//! The parts of ihs_shared (`ihs/platform_view.h`, `flutter_texture_registrar.h`),
//! EGL, GLES 3.0 and the Dart API this library uses.
//!
//! Everything is looked up at run time.  The library loads in a shell that
//! lacks a function, or in no shell at all, and says so instead of failing.

use std::ffi::{c_char, c_int, c_uint, c_void, CStr};
use std::mem::transmute_copy;
use std::sync::OnceLock;

extern "C" {
    fn dlopen(name: *const c_char, flags: c_int) -> *mut c_void;
    fn dlsym(handle: *mut c_void, name: *const c_char) -> *mut c_void;
}
const RTLD_LAZY: c_int = 1;

/// `T` must be a function pointer type.
unsafe fn cast<T: Copy>(p: *mut c_void) -> Option<T> {
    assert_eq!(std::mem::size_of::<T>(), std::mem::size_of::<*mut c_void>());
    (!p.is_null()).then(|| transmute_copy(&p))
}

unsafe fn global<T: Copy>(name: &CStr) -> Option<T> {
    // RTLD_DEFAULT: the shell links libihs_shared, so its functions are global.
    cast(dlsym(std::ptr::null_mut(), name.as_ptr()))
}

// ---- ihs_shared ----

pub const IHS_PV_OK: c_int = 0;

#[repr(C)]
pub struct EglInfo {
    pub struct_size: usize,
    pub display: *mut c_void,
    pub context: *mut c_void,
    pub config: *mut c_void,
    pub gbm_device: *mut c_void,
}

pub type Registrar = *mut c_void;
pub type Task = unsafe extern "C" fn(*mut c_void);
pub type SurfaceCallback =
    unsafe extern "C" fn(usize, usize, *mut c_void) -> *const SurfaceDescriptor;

#[repr(C)]
pub struct SurfaceDescriptor {
    pub struct_size: usize,
    pub handle: *mut c_void,
    pub width: usize,
    pub height: usize,
    pub visible_width: usize,
    pub visible_height: usize,
    pub format: c_int,
    pub release_callback: Option<Task>,
    pub release_context: *mut c_void,
}

#[repr(C)]
pub struct SurfaceConfig {
    pub struct_size: usize,
    pub surface_type: c_int,
    pub callback: SurfaceCallback,
    pub user_data: *mut c_void,
}

/// `FlutterDesktopTextureInfo` with the GPU surface half of its union, which
/// is the larger one.
#[repr(C)]
pub struct TextureInfo {
    pub texture_type: c_int,
    pub gpu_surface: SurfaceConfig,
}
pub const GPU_SURFACE_TEXTURE: c_int = 1;
pub const SURFACE_GL_TEXTURE_PER_FRAME: c_int = 5;
pub const PIXEL_FORMAT_RGBA8888: c_int = 1;

#[derive(Clone, Copy)]
pub struct Ihs {
    pub post_platform_task: unsafe extern "C" fn(Task, *mut c_void) -> c_int,
    pub egl_context: unsafe extern "C" fn(*mut EglInfo) -> c_int,
    pub texture_registrar: unsafe extern "C" fn() -> Registrar,
    pub register: unsafe extern "C" fn(Registrar, *const TextureInfo) -> i64,
    pub unregister: unsafe extern "C" fn(Registrar, i64, Option<Task>, *mut c_void),
    pub mark_frame: unsafe extern "C" fn(Registrar, i64) -> bool,
    pub begin_work: unsafe extern "C" fn(Registrar) -> bool,
    pub end_work: unsafe extern "C" fn(Registrar),
}

/// None outside ivi-homescreen, or in one older than ABI 1.27.
pub fn ihs() -> Option<&'static Ihs> {
    static IHS: OnceLock<Option<Ihs>> = OnceLock::new();
    IHS.get_or_init(|| unsafe {
        Some(Ihs {
            post_platform_task: global(c"ihs_pv_post_platform_task")?,
            egl_context: global(c"ihs_pv_egl_context")?,
            texture_registrar: global(c"ihs_pv_texture_registrar")?,
            register: global(c"FlutterDesktopTextureRegistrarRegisterExternalTexture")?,
            unregister: global(c"FlutterDesktopTextureRegistrarUnregisterExternalTexture")?,
            mark_frame: global(c"FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable")?,
            begin_work: global(c"FlutterDesktopTextureBeginWork")?,
            end_work: global(c"FlutterDesktopTextureEndWork")?,
        })
    })
    .as_ref()
}

// ---- EGL and GLES ----

pub type GetProc = unsafe extern "C" fn(*const c_char) -> *mut c_void;
pub type Sync = *mut c_void;

pub const EGL_CONTEXT_CLIENT_VERSION: i32 = 0x3098;
pub const EGL_NONE: i32 = 0x3038;

pub const GL_TEXTURE_2D: c_uint = 0x0DE1;
pub const GL_RGBA8: c_uint = 0x8058;
pub const GL_READ_FRAMEBUFFER: c_uint = 0x8CA8;
pub const GL_DRAW_FRAMEBUFFER: c_uint = 0x8CA9;
pub const GL_COLOR_ATTACHMENT0: c_uint = 0x8CE0;
pub const GL_FRAMEBUFFER_COMPLETE: c_uint = 0x8CD5;
pub const GL_COLOR_BUFFER_BIT: c_uint = 0x4000;
pub const GL_NEAREST: c_uint = 0x2600;
pub const GL_LINEAR: c_int = 0x2601;
pub const GL_CLAMP_TO_EDGE: c_int = 0x812F;
pub const GL_TEXTURE_MAG_FILTER: c_uint = 0x2800;
pub const GL_TEXTURE_MIN_FILTER: c_uint = 0x2801;
pub const GL_TEXTURE_WRAP_S: c_uint = 0x2802;
pub const GL_TEXTURE_WRAP_T: c_uint = 0x2803;
pub const GL_SCISSOR_TEST: c_uint = 0x0C11;
pub const GL_SYNC_GPU_COMMANDS_COMPLETE: c_uint = 0x9117;
pub const GL_TIMEOUT_EXPIRED: c_uint = 0x911B;
pub const GL_TIMEOUT_IGNORED: u64 = !0;

macro_rules! table {
    ($name:ident { $($field:ident: $sym:literal fn($($arg:ty),*) $(-> $ret:ty)?;)* }) => {
        #[derive(Clone, Copy)]
        pub struct $name { $(pub $field: unsafe extern "C" fn($($arg),*) $(-> $ret)?,)* }
        impl $name {
            unsafe fn load(get: impl Fn(&CStr) -> *mut c_void) -> Option<Self> {
                Some(Self { $($field: cast(get($sym))?,)* })
            }
        }
    };
}

table!(Egl {
    get_proc_address: c"eglGetProcAddress" fn(*const c_char) -> *mut c_void;
    create_context: c"eglCreateContext"
        fn(*mut c_void, *mut c_void, *mut c_void, *const i32) -> *mut c_void;
    make_current: c"eglMakeCurrent"
        fn(*mut c_void, *mut c_void, *mut c_void, *mut c_void) -> c_uint;
    current_context: c"eglGetCurrentContext" fn() -> *mut c_void;
    get_error: c"eglGetError" fn() -> i32;
});

table!(Gl {
    gen_textures: c"glGenTextures" fn(c_int, *mut c_uint);
    delete_textures: c"glDeleteTextures" fn(c_int, *const c_uint);
    bind_texture: c"glBindTexture" fn(c_uint, c_uint);
    tex_storage_2d: c"glTexStorage2D" fn(c_uint, c_int, c_uint, c_int, c_int);
    tex_parameteri: c"glTexParameteri" fn(c_uint, c_uint, c_int);
    gen_framebuffers: c"glGenFramebuffers" fn(c_int, *mut c_uint);
    delete_framebuffers: c"glDeleteFramebuffers" fn(c_int, *const c_uint);
    bind_framebuffer: c"glBindFramebuffer" fn(c_uint, c_uint);
    framebuffer_texture_2d: c"glFramebufferTexture2D"
        fn(c_uint, c_uint, c_uint, c_uint, c_int);
    check_framebuffer_status: c"glCheckFramebufferStatus" fn(c_uint) -> c_uint;
    blit_framebuffer: c"glBlitFramebuffer"
        fn(c_int, c_int, c_int, c_int, c_int, c_int, c_int, c_int, c_uint, c_uint);
    disable: c"glDisable" fn(c_uint);
    fence_sync: c"glFenceSync" fn(c_uint, c_uint) -> Sync;
    wait_sync: c"glWaitSync" fn(Sync, c_uint, u64);
    client_wait_sync: c"glClientWaitSync" fn(Sync, c_uint, u64) -> c_uint;
    delete_sync: c"glDeleteSync" fn(Sync);
    flush: c"glFlush" fn();
    get_error: c"glGetError" fn() -> c_uint;
});

pub fn egl() -> Option<&'static Egl> {
    static EGL: OnceLock<Option<Egl>> = OnceLock::new();
    EGL.get_or_init(|| unsafe {
        let lib = dlopen(c"libEGL.so.1".as_ptr(), RTLD_LAZY);
        if lib.is_null() {
            return None;
        }
        Egl::load(|name| dlsym(lib, name.as_ptr()))
    })
    .as_ref()
}

/// The functions of EGL's GLES driver, the same in every context.
pub fn gl() -> Option<&'static Gl> {
    static GL: OnceLock<Option<Gl>> = OnceLock::new();
    GL.get_or_init(|| {
        let egl = egl()?;
        unsafe { Gl::load(|name| (egl.get_proc_address)(name.as_ptr())) }
    })
    .as_ref()
}

// ---- Dart ----

/// `Dart_CObject`, as far as an integer and an array of them need it.
#[repr(C)]
pub struct CObject {
    kind: c_int,
    value: CValue,
}
#[repr(C)]
union CValue {
    int64: i64,
    array: CArray,
    /// The real union's largest member is five words.
    _size: [usize; 5],
}
#[repr(C)]
#[derive(Clone, Copy)]
struct CArray {
    length: isize,
    values: *mut *mut CObject,
}
const COBJECT_INT64: c_int = 3;
const COBJECT_ARRAY: c_int = 6;

pub type PostCObject = unsafe extern "C" fn(i64, *mut CObject) -> bool;

/// Sends `[a, b, c]`.  False when the port's isolate is gone.
pub unsafe fn post_reply(post: PostCObject, port: i64, reply: [i64; 3]) -> bool {
    let mut ints = reply.map(|v| CObject {
        kind: COBJECT_INT64,
        value: CValue { int64: v },
    });
    let base = ints.as_mut_ptr();
    let mut values = [base, base.add(1), base.add(2)];
    let mut message = CObject {
        kind: COBJECT_ARRAY,
        value: CValue {
            array: CArray {
                length: 3,
                values: values.as_mut_ptr(),
            },
        },
    };
    post(port, &mut message)
}
