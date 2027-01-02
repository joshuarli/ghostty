//! Objective-C runtime declarations used by zig-objc and Ghostty.
const builtin = @import("builtin");

pub const objc_class = opaque {};
pub const objc_selector = opaque {};
pub const objc_property = opaque {};
pub const objc_ivar = opaque {};
pub const objc_object = extern struct { isa: Class };
pub const Protocol = objc_object;
pub const id = [*c]objc_object;
pub const Class = ?*objc_class;
pub const SEL = ?*objc_selector;
pub const objc_property_t = ?*objc_property;
pub const Ivar = ?*objc_ivar;
pub const BOOL = if (builtin.os.tag == .macos and builtin.cpu.arch == .x86_64) i8 else bool;
pub const IMP = ?*const fn () callconv(.c) void;

pub const objc_super = extern struct {
    receiver: id,
    super_class: Class,
};
pub const objc_method_description = extern struct {
    name: SEL,
    types: [*c]u8,
};

comptime {
    if (@sizeOf(usize) == 8) {
        if (@sizeOf(objc_super) != 16 or @offsetOf(objc_super, "super_class") != 8) @compileError("invalid objc_super layout");
        if (@sizeOf(objc_method_description) != 16 or @offsetOf(objc_method_description, "types") != 8) @compileError("invalid objc_method_description layout");
    }
}

pub extern "c" fn objc_getClass(name: [*:0]const u8) Class;
pub extern "c" fn objc_getMetaClass(name: [*:0]const u8) Class;
pub extern "c" fn objc_allocateClassPair(superclass: Class, name: [*:0]const u8, extra_bytes: usize) Class;
pub extern "c" fn objc_registerClassPair(cls: Class) void;
pub extern "c" fn objc_disposeClassPair(cls: Class) void;
pub extern "c" fn objc_getProtocol(name: [*:0]const u8) ?*Protocol;
pub extern "c" fn objc_enumerationMutation(object: id) void;
pub extern "c" fn sel_registerName(name: [*:0]const u8) SEL;
pub extern "c" fn sel_getName(selector: SEL) [*:0]const u8;

pub extern "c" fn class_getProperty(cls: Class, name: [*:0]const u8) objc_property_t;
pub extern "c" fn class_copyPropertyList(cls: Class, count: ?*c_uint) [*c]objc_property_t;
pub extern "c" fn class_copyProtocolList(cls: Class, count: ?*c_uint) [*c]?*Protocol;
pub extern "c" fn class_isMetaClass(cls: Class) BOOL;
pub extern "c" fn class_getInstanceSize(cls: Class) usize;
pub extern "c" fn class_respondsToSelector(cls: Class, selector: SEL) BOOL;
pub extern "c" fn class_conformsToProtocol(cls: Class, protocol: ?*Protocol) BOOL;
pub extern "c" fn class_addProtocol(cls: Class, protocol: ?*Protocol) BOOL;
pub extern "c" fn class_replaceMethod(cls: Class, selector: SEL, imp: IMP, types: [*c]const u8) IMP;
pub extern "c" fn class_addMethod(cls: Class, selector: SEL, imp: IMP, types: [*c]const u8) BOOL;
pub extern "c" fn class_addIvar(cls: Class, name: [*:0]const u8, size: usize, alignment: u8, types: [*c]const u8) BOOL;

pub extern "c" fn object_getClass(object: id) Class;
pub extern "c" fn object_getClassName(object: id) [*:0]const u8;
pub extern "c" fn object_copy(object: id, size: usize) id;
pub extern "c" fn object_dispose(object: id) id;
pub extern "c" fn object_isClass(object: id) BOOL;
pub extern "c" fn object_getInstanceVariable(object: id, name: [*:0]const u8, value: ?*?*anyopaque) Ivar;
pub extern "c" fn object_getIvar(object: id, ivar: Ivar) id;
pub extern "c" fn object_setIvar(object: id, ivar: Ivar, value: id) void;

pub extern "c" fn property_getName(property: objc_property_t) [*:0]const u8;
pub extern "c" fn property_copyAttributeValue(property: objc_property_t, name: [*:0]const u8) ?[*:0]u8;
pub extern "c" fn protocol_conformsToProtocol(protocol: ?*Protocol, other: ?*Protocol) BOOL;
pub extern "c" fn protocol_isEqual(protocol: ?*Protocol, other: ?*Protocol) BOOL;
pub extern "c" fn protocol_getName(protocol: ?*Protocol) [*:0]const u8;
pub extern "c" fn protocol_getProperty(protocol: ?*Protocol, name: [*:0]const u8, required: BOOL, instance: BOOL) objc_property_t;
pub extern "c" fn protocol_getMethodDescription(protocol: ?*Protocol, selector: SEL, required: BOOL, instance: BOOL) objc_method_description;

// These are only taken by address and cast to their call-site-specific ABI.
pub extern "c" fn objc_msgSend() void;
pub extern "c" fn objc_msgSendSuper() void;
pub extern "c" fn objc_msgSend_stret() void;
pub extern "c" fn objc_msgSendSuper_stret() void;
pub extern "c" fn objc_msgSend_fpret() void;
