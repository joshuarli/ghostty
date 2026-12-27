//! Win32 declarations that the shared terminal core in `src/terminal/`
//! names. No supported target compiles them.

const windows = @import("std").os.windows;

const DWORD = windows.DWORD;
const LPVOID = windows.LPVOID;
const SIZE_T = windows.SIZE_T;

pub const ERROR_SUCCESS = 0;
pub const MEM_COMMIT = 0x1000;
pub const MEM_RELEASE = 0x8000;
pub const MEM_RESERVE = 0x2000;
pub const PAGE_READWRITE = 0x04;

pub const exp = struct {
    pub const kernel32 = struct {
        pub extern "kernel32" fn VirtualAlloc(
            lpAddress: ?LPVOID,
            dwSize: SIZE_T,
            flAllocationType: DWORD,
            flProtect: DWORD,
        ) callconv(.winapi) ?LPVOID;
        pub extern "kernel32" fn VirtualFree(
            lpAddress: ?LPVOID,
            dwSize: SIZE_T,
            dwFreeType: DWORD,
        ) callconv(.winapi) windows.BOOL;
        /// https://learn.microsoft.com/en-us/windows/win32/api/memoryapi/nf-memoryapi-discardvirtualmemory
        pub extern "kernel32" fn DiscardVirtualMemory(
            VirtualAddress: windows.PVOID,
            Size: SIZE_T,
        ) callconv(.winapi) DWORD;
    };
};
