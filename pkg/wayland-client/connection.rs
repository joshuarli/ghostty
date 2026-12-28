//! The part of libwayland-client's C interface that Ghostty uses through
//! zig-wayland, over the Rust protocol backend. Zig's bindings install one dispatcher for each proxy,
//! so no listener needs a foreign function library.
//!
//! One thread owns the display and every proxy.

use std::collections::{HashMap, VecDeque};
use std::ffi::{CStr, CString, c_char, c_int, c_void};
use std::fmt::{self, Debug, Formatter};
use std::os::fd::{IntoRawFd, OwnedFd, RawFd};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock, Weak};
use std::{io, ptr, slice};

use wayland_client::Connection;
use wayland_client::backend::protocol::{
    ANONYMOUS_INTERFACE, AllowNull, Argument, ArgumentType, Interface, Message, MessageDesc,
    wl_argument, wl_interface, wl_message,
};
use wayland_client::backend::{Backend, ObjectData, ObjectId, ReadEventsGuard, WaylandError};

const EPROTO: i32 = 71;
const DESTROY: u32 = 1;

unsafe extern "C" {
    safe fn __errno_location() -> *mut c_int;
}

type Dispatcher = unsafe extern "C" fn(
    *const c_void,
    *const Proxy,
    u32,
    *const wl_message,
    *mut wl_argument,
) -> c_int;

struct Listener {
    dispatcher: Dispatcher,
    implementation: *const c_void,
    data: *mut c_void,
}

// SAFETY: The connection's single thread installs, reads and calls listeners.
unsafe impl Send for Listener {}
// SAFETY: As above.
unsafe impl Sync for Listener {}

struct Event {
    receiver: Arc<Proxy>,
    message: Message<ObjectId, OwnedFd>,
    child: Option<Arc<Proxy>>,
}

struct Session {
    connection: Connection,
    events: Mutex<VecDeque<Event>>,
}

impl Session {
    fn events(&self) -> std::sync::MutexGuard<'_, VecDeque<Event>> {
        self.events.lock().unwrap()
    }
}

pub struct Proxy {
    session: Weak<Session>,
    id: OnceLock<ObjectId>,
    interface: &'static wl_interface,
    version: u32,
    listener: OnceLock<Listener>,
    destroyed: AtomicBool,
}

impl Proxy {
    fn new(session: Weak<Session>, interface: &'static wl_interface, version: u32) -> Self {
        Self {
            session,
            id: OnceLock::new(),
            interface,
            version,
            listener: OnceLock::new(),
            destroyed: AtomicBool::new(false),
        }
    }

    fn id(&self) -> ObjectId {
        self.id.get().cloned().unwrap_or_else(ObjectId::null)
    }

    /// Stops events. The id is free once the compositor also forgets it.
    fn close(&self) {
        self.destroyed.store(true, Ordering::Relaxed);
        if let Some(session) = self.session.upgrade() {
            // A callback that fired has no object left.
            let _ = session.connection.backend().destroy_object(&self.id());
        }
    }
}

impl ObjectData for Proxy {
    fn event(
        self: Arc<Self>,
        _: &Backend,
        message: Message<ObjectId, OwnedFd>,
    ) -> Option<Arc<dyn ObjectData>> {
        let session = self.session.upgrade();
        let events = messages(self.interface.events, self.interface.event_count);
        let types = events[usize::from(message.opcode)].types;
        let child = message.args.iter().enumerate().find_map(|(index, arg)| {
            let Argument::NewId(id) = arg else { return None };
            // SAFETY: The bindings give one type for each argument and an
            // interface for each object that an event creates.
            let interface = unsafe { &**types.add(index) };
            let child = Self::new(self.session.clone(), interface, self.version);
            child.id.get_or_init(|| id.clone());
            Some(Arc::new(child))
        });
        let data = child.clone().map(|child| child as Arc<dyn ObjectData>);
        if let Some(session) = session {
            session.events().push_back(Event { receiver: self, message, child });
        }
        data
    }

    fn destroyed(&self, _: ObjectId) {}

    fn debug(&self, f: &mut Formatter<'_>) -> fmt::Result {
        Debug::fmt(&self.id(), f)
    }
}

/// The bindings use one pointer as the display and as its proxy.
#[repr(C)]
pub struct Display {
    proxy: Proxy,
    session: Arc<Session>,
    reading: Mutex<Option<ReadEventsGuard>>,
}

impl Display {
    fn reading(&self) -> Option<ReadEventsGuard> {
        self.reading.lock().unwrap().take()
    }
}

fn messages(first: *const wl_message, count: c_int) -> &'static [wl_message] {
    if first.is_null() {
        return &[];
    }
    // SAFETY: Every interface is a constant in the bindings with this count.
    unsafe { slice::from_raw_parts(first, count.unsigned_abs() as usize) }
}

fn text(string: *const c_char) -> &'static str {
    // SAFETY: Names and signatures are constant strings in the bindings.
    unsafe { CStr::from_ptr(string) }.to_str().expect("protocol names are ASCII")
}

/// Describes an interface to the backend once and keeps it for the process.
fn describe(interface: &'static wl_interface) -> &'static Interface {
    static KNOWN: Mutex<Option<HashMap<usize, &'static Interface>>> = Mutex::new(None);
    let key = ptr::from_ref(interface).addr();
    let known = || KNOWN.lock().unwrap();
    if let Some(described) = known().get_or_insert_default().get(&key) {
        return described;
    }
    let name = text(interface.name);
    let requests = messages(interface.requests, interface.request_count);
    let events = messages(interface.events, interface.event_count);
    let described = Box::leak(Box::new(Interface {
        name,
        version: interface.version.unsigned_abs(),
        requests: describe_messages(requests, None),
        events: describe_messages(events, Some(name)),
        c_ptr: None,
    }));
    known().get_or_insert_default().insert(key, described);
    described
}

fn describe_messages(
    messages: &'static [wl_message],
    event_of: Option<&str>,
) -> &'static [MessageDesc] {
    messages.iter().map(|message| describe_message(message, event_of)).collect::<Vec<_>>().leak()
}

/// Describes an event of the interface `event_of`, or a request.
fn describe_message(message: &'static wl_message, event_of: Option<&str>) -> MessageDesc {
    let mut since = 0;
    let mut nullable = AllowNull::No;
    let mut signature = Vec::new();
    for symbol in text(message.signature).chars() {
        signature.push(match symbol {
            '0'..='9' => {
                since = since * 10 + (symbol as u32 - '0' as u32);
                continue;
            }
            '?' => {
                nullable = AllowNull::Yes;
                continue;
            }
            'i' => ArgumentType::Int,
            'u' => ArgumentType::Uint,
            'f' => ArgumentType::Fixed,
            's' => ArgumentType::Str(nullable),
            'o' => ArgumentType::Object(nullable),
            'n' => ArgumentType::NewId,
            'a' => ArgumentType::Array,
            'h' => ArgumentType::Fd,
            _ => panic!("unknown Wayland argument type {symbol}"),
        });
        nullable = AllowNull::No;
    }
    let interface = |index| -> Option<&'static wl_interface> {
        if message.types.is_null() {
            return None;
        }
        // SAFETY: A type list has one entry for each argument, null or constant.
        unsafe { (*message.types.add(index)).as_ref() }
    };
    let arguments = || signature.iter().enumerate();
    MessageDesc {
        name: text(message.name),
        since: since.max(1),
        // The C description cannot say that this event ends its object.
        is_destructor: event_of == Some("wl_callback"),
        // Requests name their child in the call.
        child_interface: arguments()
            .find(|(_, kind)| event_of.is_some() && **kind == ArgumentType::NewId)
            .and_then(|(index, _)| interface(index))
            .map(describe),
        // The backend compares only names here, and interfaces refer to each other.
        arg_interfaces: arguments()
            .filter(|(_, kind)| matches!(kind, ArgumentType::Object(_)))
            .map(|(index, _)| match interface(index) {
                Some(interface) => &*Box::leak(Box::new(Interface {
                    name: text(interface.name),
                    ..ANONYMOUS_INTERFACE
                })),
                None => &ANONYMOUS_INTERFACE,
            })
            .collect::<Vec<_>>()
            .leak(),
        signature: signature.leak(),
    }
}

/// Returns 0, or -1 with errno set as libwayland does.
fn status(result: Result<(), WaylandError>) -> c_int {
    let errno = match result {
        Ok(()) => return 0,
        Err(WaylandError::Io(error)) => error.raw_os_error().unwrap_or(EPROTO),
        Err(WaylandError::Protocol(_)) => EPROTO,
    };
    // SAFETY: errno is valid for the life of its thread.
    unsafe { *__errno_location() = errno };
    -1
}

#[repr(C)]
struct Array {
    size: usize,
    alloc: usize,
    data: *mut c_void,
}

/// Calls the receiver's listener. An event nobody can receive closes what it carries.
fn deliver(session: &Session, event: Event) {
    let Event { receiver, message, child } = event;
    let listener = receiver.listener.get().filter(|_| !receiver.destroyed.load(Ordering::Relaxed));
    let Some(listener) = listener else {
        if let Some(child) = child {
            child.close();
        }
        return;
    };
    let descriptions = messages(receiver.interface.events, receiver.interface.event_count);
    let description = &descriptions[usize::from(message.opcode)];
    let mut strings: Vec<Box<CString>> = Vec::new();
    let mut arrays: Vec<(Box<Array>, Vec<u32>)> = Vec::new();
    let mut args = Vec::with_capacity(message.args.len());
    for arg in message.args {
        args.push(match arg {
            Argument::Int(i) => wl_argument { i },
            Argument::Uint(u) => wl_argument { u },
            Argument::Fixed(f) => wl_argument { f },
            Argument::Fd(fd) => wl_argument { h: fd.into_raw_fd() },
            Argument::Str(string) => {
                let s = string.as_ref().map_or(ptr::null(), |string| string.as_ptr());
                strings.extend(string);
                wl_argument { s }
            }
            Argument::Object(id) => {
                let proxy = session.connection.backend().get_data(id).ok();
                let proxy = proxy.and_then(|data| data.downcast_arc::<Proxy>().ok());
                let proxy = proxy.filter(|proxy| !proxy.destroyed.load(Ordering::Relaxed));
                wl_argument { o: proxy.map_or(ptr::null(), |proxy| Arc::as_ptr(&proxy)).cast() }
            }
            Argument::NewId(_) => {
                let child = child.clone().map_or(ptr::null(), Arc::into_raw);
                wl_argument { o: child.cast() }
            }
            Argument::Array(bytes) => {
                // The bindings read arrays as aligned words.
                let mut words = vec![0_u32; bytes.len().div_ceil(4)];
                for (word, bytes) in words.iter_mut().zip(bytes.chunks(4)) {
                    let mut word_bytes = [0; 4];
                    word_bytes[..bytes.len()].copy_from_slice(bytes);
                    *word = u32::from_ne_bytes(word_bytes);
                }
                let mut array = Box::new(Array {
                    size: bytes.len(),
                    alloc: words.len() * 4,
                    data: words.as_mut_ptr().cast(),
                });
                let a = ptr::from_mut(&mut *array);
                arrays.push((array, words));
                wl_argument { a: a.cast() }
            }
        });
    }
    // SAFETY: The bindings gave this dispatcher the implementation and data. The
    // arguments match the event's signature and live until it returns.
    unsafe {
        (listener.dispatcher)(
            listener.implementation,
            Arc::as_ptr(&receiver),
            message.opcode.into(),
            description,
            args.as_mut_ptr(),
        );
    }
}

fn dispatch(display: &Display) -> Result<(), WaylandError> {
    if let Some(error) = display.session.connection.backend().last_error() {
        return Err(error);
    }
    loop {
        let event = display.session.events().pop_front();
        let Some(event) = event else { return Ok(()) };
        deliver(&display.session, event);
    }
}

fn open(connection: Connection, interface: &'static wl_interface) -> *mut Display {
    let id = connection.backend().display_id();
    let session = Arc::new(Session { connection, events: Mutex::default() });
    let proxy = Proxy::new(Arc::downgrade(&session), interface, 1);
    proxy.id.get_or_init(|| id);
    Box::into_raw(Box::new(Display { proxy, session, reading: Mutex::default() }))
}

/// Connects to the compositor that the environment names. Null when `name` is
/// given or the connection fails.
#[unsafe(no_mangle)]
extern "C" fn wl_display_connect(name: *const c_char) -> *mut Display {
    // The backend describes the display itself, so only its name is needed here.
    static DISPLAY: wl_interface = wl_interface {
        name: c"wl_display".as_ptr(),
        version: 1,
        request_count: 0,
        requests: ptr::null(),
        event_count: 0,
        events: ptr::null(),
    };
    if !name.is_null() {
        return ptr::null_mut();
    }
    match Connection::connect_to_env() {
        Ok(connection) => open(connection, &DISPLAY),
        Err(error) => {
            eprintln!("cannot connect to the Wayland compositor: {error}");
            ptr::null_mut()
        }
    }
}

/// # Safety
/// Pass a live display once, after destroying its proxies and outside its listeners.
#[unsafe(no_mangle)]
unsafe extern "C" fn wl_display_disconnect(display: *mut Display) {
    // SAFETY: The caller passes the pointer that open returned.
    let display = unsafe { Box::from_raw(display) };
    // Queued events hold proxies, and an unread guard holds the connection.
    drop(display.reading());
    let events = std::mem::take(&mut *display.session.events());
    drop(events);
}

/// # Safety
/// Pass a live display.
#[unsafe(no_mangle)]
unsafe extern "C" fn wl_display_get_fd(display: &Display) -> RawFd {
    use std::os::fd::AsRawFd;
    display.session.connection.backend().poll_fd().as_raw_fd()
}

/// Returns -1 while events wait to be dispatched.
///
/// # Safety
/// Pass a live display.
#[unsafe(no_mangle)]
unsafe extern "C" fn wl_display_prepare_read(display: &Display) -> c_int {
    if !display.session.events().is_empty() {
        return status(Err(io::Error::from_raw_os_error(11).into()));
    }
    let guard = display.session.connection.prepare_read();
    *display.reading.lock().unwrap() = guard;
    0
}

/// # Safety
/// Pass a live display.
#[unsafe(no_mangle)]
unsafe extern "C" fn wl_display_cancel_read(display: &Display) {
    drop(display.reading());
}

/// # Safety
/// Pass a live display.
#[unsafe(no_mangle)]
unsafe extern "C" fn wl_display_read_events(display: &Display) -> c_int {
    status(match display.reading().map(ReadEventsGuard::read) {
        Some(Err(WaylandError::Io(error))) if error.kind() == io::ErrorKind::WouldBlock => Ok(()),
        Some(result) => result.map(drop),
        None => Ok(()),
    })
}

/// # Safety
/// Pass a live display.
#[unsafe(no_mangle)]
unsafe extern "C" fn wl_display_dispatch_pending(display: &Display) -> c_int {
    status(dispatch(display))
}

/// # Safety
/// Pass a live display.
#[unsafe(no_mangle)]
unsafe extern "C" fn wl_display_flush(display: &Display) -> c_int {
    status(display.session.connection.flush())
}

/// # Safety
/// Pass a live display.
#[unsafe(no_mangle)]
unsafe extern "C" fn wl_display_roundtrip(display: &Display) -> c_int {
    status(display.session.connection.roundtrip().and_then(|_| dispatch(display)))
}

/// # Safety
/// Pass a live proxy.
#[unsafe(no_mangle)]
unsafe extern "C" fn wl_proxy_get_id(proxy: &Proxy) -> u32 {
    proxy.id().protocol_id()
}

/// # Safety
/// Pass a live proxy.
#[unsafe(no_mangle)]
unsafe extern "C" fn wl_proxy_get_version(proxy: &Proxy) -> u32 {
    proxy.version
}

/// # Safety
/// Pass a live proxy.
#[unsafe(no_mangle)]
unsafe extern "C" fn wl_proxy_get_user_data(proxy: &Proxy) -> *mut c_void {
    proxy.listener.get().map_or(ptr::null_mut(), |listener| listener.data)
}

/// Returns -1 when the proxy already has a listener.
///
/// # Safety
/// Pass a live proxy. The dispatcher must accept the implementation and data
/// for as long as the proxy can receive events.
#[unsafe(no_mangle)]
unsafe extern "C" fn wl_proxy_add_dispatcher(
    proxy: &Proxy,
    dispatcher: Dispatcher,
    implementation: *const c_void,
    data: *mut c_void,
) -> c_int {
    let listener = Listener { dispatcher, implementation, data };
    if proxy.listener.set(listener).is_ok() { 0 } else { -1 }
}

/// # Safety
/// Pass a live proxy once. Its own listener may do so.
#[unsafe(no_mangle)]
unsafe extern "C" fn wl_proxy_destroy(proxy: *const Proxy) {
    // SAFETY: The bindings own the reference that Arc::into_raw gave them.
    let proxy = unsafe { Arc::from_raw(proxy) };
    proxy.close();
}

/// Sends a request. Returns the object it creates, or null.
///
/// # Safety
/// `args` must match the request's signature.
#[unsafe(no_mangle)]
unsafe extern "C" fn wl_proxy_marshal_array_flags(
    proxy: *const Proxy,
    opcode: u32,
    interface: Option<&'static wl_interface>,
    version: u32,
    flags: u32,
    args: *const wl_argument,
) -> *const Proxy {
    // SAFETY: The caller passes a live proxy or display.
    let sender = unsafe { &*proxy };
    let created = sender.session.upgrade().and_then(|session| {
        let backend = session.connection.backend();
        let sender_id = sender.id();
        let request = sender_id.interface().requests.get(opcode as usize)?;
        // SAFETY: The caller supplies one matching argument for each type.
        let args = request.signature.iter().enumerate().map(|(index, kind)| unsafe {
            let arg = &*args.add(index);
            match kind {
                ArgumentType::Int => Argument::Int(arg.i),
                ArgumentType::Uint => Argument::Uint(arg.u),
                ArgumentType::Fixed => Argument::Fixed(arg.f),
                ArgumentType::Fd => Argument::Fd(arg.h),
                ArgumentType::NewId => Argument::NewId(ObjectId::null()),
                ArgumentType::Str(_) => Argument::Str(
                    (!arg.s.is_null()).then(|| Box::new(CStr::from_ptr(arg.s).to_owned())),
                ),
                ArgumentType::Object(_) => Argument::Object(
                    arg.o.cast::<Proxy>().as_ref().map_or_else(ObjectId::null, Proxy::id),
                ),
                ArgumentType::Array => {
                    let array = &*arg.a.cast::<Array>();
                    Argument::Array(Box::new(if array.size == 0 {
                        Vec::new()
                    } else {
                        slice::from_raw_parts(array.data.cast::<u8>(), array.size).to_vec()
                    }))
                }
            }
        });
        let message = Message { sender_id: sender_id.clone(), opcode: opcode as u16, args: args.collect() };
        let child = interface.map(|interface| {
            Arc::new(Proxy::new(sender.session.clone(), interface, version))
        });
        let spec = interface.map(|interface| (describe(interface), version));
        let data = child.clone().map(|child| child as Arc<dyn ObjectData>);
        let id = backend.send_request(message, data, spec).ok()?;
        let child = child?;
        child.id.get_or_init(|| id);
        Some(child)
    });
    if flags & DESTROY != 0 {
        // SAFETY: This flag ends the caller's use of the proxy.
        unsafe { wl_proxy_destroy(proxy) };
    }
    created.map_or(ptr::null(), Arc::into_raw)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;
    use std::os::unix::net::UnixStream;

    type Seen = Vec<(u32, u32, *const Proxy)>;

    fn message(name: &'static CStr, signature: &'static CStr, types: &[Option<&'static wl_interface>]) -> wl_message {
        let types: Vec<*const wl_interface> =
            types.iter().map(|interface| interface.map_or(ptr::null(), ptr::from_ref)).collect();
        wl_message { name: name.as_ptr(), signature: signature.as_ptr(), types: types.leak().as_ptr() }
    }

    fn interface(name: &'static CStr, requests: Vec<wl_message>, events: Vec<wl_message>) -> &'static wl_interface {
        Box::leak(Box::new(wl_interface {
            name: name.as_ptr(),
            version: 1,
            request_count: requests.len() as c_int,
            requests: requests.leak().as_ptr(),
            event_count: events.len() as c_int,
            events: events.leak().as_ptr(),
        }))
    }

    /// Records the receiver, the opcode and an object that the event creates.
    unsafe extern "C" fn record(
        seen: *const c_void,
        proxy: *const Proxy,
        opcode: u32,
        message: *const wl_message,
        args: *mut wl_argument,
    ) -> c_int {
        // SAFETY: listen passed a Seen that outlives the display.
        unsafe {
            let creates = text((*message).signature) == "n";
            let child = if creates { (*args).o.cast() } else { ptr::null() };
            (*seen.cast_mut().cast::<Seen>()).push(((*proxy).id().protocol_id(), opcode, child));
        }
        0
    }

    fn listen(proxy: *const Proxy, seen: *mut Seen) {
        // SAFETY: Tests pass live proxies, and a Seen that outlives them.
        let added = unsafe { wl_proxy_add_dispatcher(&*proxy, record, seen.cast(), ptr::null_mut()) };
        assert_eq!(added, 0);
    }

    fn connect() -> (UnixStream, *mut Display) {
        let (server, client) = UnixStream::pair().unwrap();
        let interface = interface(c"wl_display", vec![], vec![]);
        (server, open(Connection::from_socket(client).unwrap(), interface))
    }

    fn create(sender: *const Proxy, opcode: u32, interface: &'static wl_interface, args: &[wl_argument]) -> *const Proxy {
        // SAFETY: Tests pass a live sender and the arguments its request takes.
        let created = unsafe { wl_proxy_marshal_array_flags(sender, opcode, Some(interface), 1, 0, args.as_ptr()) };
        assert!(!created.is_null());
        created
    }

    fn send(server: &mut UnixStream, object: u32, opcode: u32, arg: u32) {
        let words = [object, 12 << 16 | opcode, arg];
        server.write_all(&words.map(u32::to_ne_bytes).concat()).unwrap();
    }

    fn dispatch_all(display: *mut Display) {
        // SAFETY: Tests disconnect last.
        unsafe {
            assert_eq!(wl_display_prepare_read(&*display), 0);
            assert_eq!(wl_display_read_events(&*display), 0);
            assert_eq!(wl_display_dispatch_pending(&*display), 0);
        }
    }

    #[test]
    fn a_finished_callback_frees_its_id() {
        let (mut server, display) = connect();
        let callback = interface(c"wl_callback", vec![], vec![message(c"done", c"u", &[None])]);
        let mut seen = Seen::new();
        let mut ids = Vec::new();
        for _ in 0..3 {
            let sync = create(display.cast(), 0, callback, &[wl_argument { n: 0 }]);
            listen(sync, &raw mut seen);
            // SAFETY: The callback is live until its destruction below.
            let id = unsafe { wl_proxy_get_id(&*sync) };
            send(&mut server, id, 0, 7);
            send(&mut server, 1, 1, id);
            dispatch_all(display);
            assert_eq!(seen.pop(), Some((id, 0, ptr::null())));
            // SAFETY: As above.
            unsafe { wl_proxy_destroy(sync) };
            ids.push(id);
        }
        assert_eq!(ids, [ids[0]; 3]);
        // SAFETY: Nothing uses the display after this.
        unsafe { wl_display_disconnect(display) };
    }

    #[test]
    fn a_destroyed_proxy_receives_no_queued_event() {
        let (mut server, display) = connect();
        let offer = interface(c"offer", vec![], vec![message(c"size", c"u", &[None])]);
        let device = interface(c"device", vec![], vec![message(c"offer", c"n", &[Some(offer)])]);
        let bind = message(c"bind", c"usun", &[None; 4]);
        let registry = interface(c"wl_registry", vec![bind], vec![]);
        let registry = create(display.cast(), 1, registry, &[wl_argument { n: 0 }]);
        let device = create(registry, 0, device, &[
            wl_argument { u: 1 },
            wl_argument { s: c"device".as_ptr() },
            wl_argument { u: 1 },
            wl_argument { n: 0 },
        ]);
        let mut seen = Seen::new();
        listen(device, &raw mut seen);
        // SAFETY: The device is live.
        let device_id = unsafe { wl_proxy_get_id(&*device) };
        let first = 0xff00_0000;
        send(&mut server, device_id, 0, first);
        dispatch_all(display);
        let (receiver, opcode, offer) = seen.pop().unwrap();
        assert_eq!((receiver, opcode), (device_id, 0));
        // SAFETY: The event handed over this proxy.
        assert_eq!(unsafe { wl_proxy_get_id(&*offer) }, first);
        listen(offer, &raw mut seen);
        send(&mut server, first, 0, 9);
        dispatch_all(display);
        assert_eq!(seen.pop(), Some((first, 0, ptr::null())));

        send(&mut server, first, 0, 9);
        send(&mut server, device_id, 0, first + 1);
        send(&mut server, first + 1, 0, 9);
        // SAFETY: The display and proxies are live, and each is destroyed once.
        unsafe {
            assert_eq!(wl_display_prepare_read(&*display), 0);
            assert_eq!(wl_display_read_events(&*display), 0);
            wl_proxy_destroy(offer);
            wl_proxy_destroy(device);
            assert_eq!(wl_display_dispatch_pending(&*display), 0);
            wl_proxy_destroy(registry);
            wl_display_disconnect(display);
        }
        assert_eq!(seen, []);
    }
}
