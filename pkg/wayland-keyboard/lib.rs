//! Static keyboard lookup for Ghostty's software Wayland seat.

use kbvm::lookup::LookupTable;
use kbvm::{GroupIndex, Keycode, ModifierMask};
use std::fs::File;
use std::os::fd::FromRawFd;
use std::{panic, ptr};
use wayland_client_core::keyboard;

#[derive(Debug, Default)]
#[repr(C)]
struct Key {
    symbol: u32,
    codepoint: u32,
    unshifted: u32,
    consumed: u32,
    repeats: bool,
    valid: bool,
}

/// # Safety
/// The caller transfers an open compositor keymap fd, even on failure.
#[unsafe(no_mangle)]
unsafe extern "C" fn ghostty_keymap_read(fd: i32, size: u32) -> *mut LookupTable {
    // SAFETY: The Wayland event transfers ownership of this fd.
    let file = unsafe { File::from_raw_fd(fd) };
    match panic::catch_unwind(|| keyboard::read_keymap(&file, size)) {
        Ok(Ok(table)) => Box::into_raw(Box::new(table)),
        Ok(Err(_)) | Err(_) => ptr::null_mut(),
    }
}

/// # Safety
/// Pass a live table from ghostty_keymap_read exactly once, after all lookups.
#[unsafe(no_mangle)]
unsafe extern "C" fn ghostty_keymap_free(table: *mut LookupTable) {
    // SAFETY: The seat owns the sole pointer returned by Box::into_raw.
    drop(unsafe { Box::from_raw(table) });
}

#[unsafe(no_mangle)]
extern "C" fn ghostty_keymap_lookup(
    table: &LookupTable,
    code: u32,
    group: u32,
    modifiers: u32,
) -> Key {
    panic::catch_unwind(|| translate(table, code, group, modifiers)).unwrap_or_default()
}

fn translate(table: &LookupTable, code: u32, group: u32, modifiers: u32) -> Key {
    let key = Keycode::from_x11(code);
    let lookup = |mask| table.lookup(GroupIndex(group), mask, key).with_ctrl_transform(false);
    let single = |mask| {
        let mut symbols = lookup(mask).into_iter();
        let first = symbols.next()?;
        symbols.next().is_none().then_some(first)
    };
    let mask = ModifierMask(modifiers);
    let typed = single(mask);
    let character = |mask| single(mask).and_then(|sym| sym.char()).map_or(0, u32::from);
    // Ghostty also reports modifiers a key consumes while they are up.
    let consumed = |bit| {
        let probe = mask | bit;
        probe & !lookup(probe).remaining_mods() & bit
    };
    Key {
        symbol: typed.map_or(0, |sym| sym.keysym().0),
        codepoint: typed.and_then(|sym| sym.char()).map_or(0, u32::from),
        unshifted: character(ModifierMask::NONE),
        consumed: (consumed(ModifierMask::SHIFT) | consumed(ModifierMask::MOD1)).0,
        repeats: table.repeats(key),
        valid: true,
    }
}
