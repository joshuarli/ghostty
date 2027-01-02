//! The Apple system interfaces this package calls, declared by hand so that
//! building it needs no Apple SDK. Only names the package uses are here; the
//! constants are the values of the system ABI. `abi_test.zig` compares every
//! declaration with the system headers on a Mac that has them.

// Scalar and runtime types

pub const UInt8 = u8;
pub const UInt16 = c_ushort;
pub const SInt16 = c_short;
pub const UInt32 = c_uint;
pub const FourCharCode = UInt32;
pub const OSType = FourCharCode;
pub const Boolean = u8;
pub const UniChar = UInt16;
pub extern fn os_release(object: ?*anyopaque) void;
pub const kern_return_t = c_int;

// CoreFoundation

pub const CFOptionFlags = c_ulong;
pub const CFHashCode = c_ulong;
pub const CFIndex = c_long;
pub const CFTypeRef = ?*const anyopaque;
pub const __CFString = opaque {};
pub const CFStringRef = ?*const __CFString;
pub const CFMutableStringRef = ?*__CFString;
pub const CFComparisonResult = CFIndex;
pub const CFRange = extern struct {
    location: CFIndex,
    length: CFIndex,
};
pub const __CFAllocator = opaque {};
pub const CFAllocatorRef = ?*const __CFAllocator;
pub extern const kCFAllocatorNull: CFAllocatorRef;
pub extern fn CFRetain(cf: CFTypeRef) CFTypeRef;
pub extern fn CFRelease(cf: CFTypeRef) void;
pub const CFArrayRetainCallBack = ?*const fn (allocator: CFAllocatorRef, value: ?*const anyopaque) callconv(.c) ?*const anyopaque;
pub const CFArrayReleaseCallBack = ?*const fn (allocator: CFAllocatorRef, value: ?*const anyopaque) callconv(.c) void;
pub const CFArrayCopyDescriptionCallBack = ?*const fn (value: ?*const anyopaque) callconv(.c) CFStringRef;
pub const CFArrayEqualCallBack = ?*const fn (value1: ?*const anyopaque, value2: ?*const anyopaque) callconv(.c) Boolean;
pub const CFArrayCallBacks = extern struct {
    version: CFIndex,
    retain: CFArrayRetainCallBack,
    release: CFArrayReleaseCallBack,
    copyDescription: CFArrayCopyDescriptionCallBack,
    equal: CFArrayEqualCallBack,
};
pub extern const kCFTypeArrayCallBacks: CFArrayCallBacks;
pub const __CFArray = opaque {};
pub const CFArrayRef = ?*const __CFArray;
pub const CFDictionaryRetainCallBack = ?*const fn (allocator: CFAllocatorRef, value: ?*const anyopaque) callconv(.c) ?*const anyopaque;
pub const CFDictionaryReleaseCallBack = ?*const fn (allocator: CFAllocatorRef, value: ?*const anyopaque) callconv(.c) void;
pub const CFDictionaryCopyDescriptionCallBack = ?*const fn (value: ?*const anyopaque) callconv(.c) CFStringRef;
pub const CFDictionaryEqualCallBack = ?*const fn (value1: ?*const anyopaque, value2: ?*const anyopaque) callconv(.c) Boolean;
pub const CFDictionaryHashCallBack = ?*const fn (value: ?*const anyopaque) callconv(.c) CFHashCode;
pub const CFDictionaryKeyCallBacks = extern struct {
    version: CFIndex,
    retain: CFDictionaryRetainCallBack,
    release: CFDictionaryReleaseCallBack,
    copyDescription: CFDictionaryCopyDescriptionCallBack,
    equal: CFDictionaryEqualCallBack,
    hash: CFDictionaryHashCallBack,
};
pub extern const kCFTypeDictionaryKeyCallBacks: CFDictionaryKeyCallBacks;
pub const CFDictionaryValueCallBacks = extern struct {
    version: CFIndex,
    retain: CFDictionaryRetainCallBack,
    release: CFDictionaryReleaseCallBack,
    copyDescription: CFDictionaryCopyDescriptionCallBack,
    equal: CFDictionaryEqualCallBack,
};
pub extern const kCFTypeDictionaryValueCallBacks: CFDictionaryValueCallBacks;
pub const __CFDictionary = opaque {};
pub const CFDictionaryRef = ?*const __CFDictionary;
pub const CFMutableDictionaryRef = ?*__CFDictionary;
pub extern fn CFDictionaryCreate(allocator: CFAllocatorRef, keys: [*c]?*const anyopaque, values: [*c]?*const anyopaque, numValues: CFIndex, keyCallBacks: [*c]const CFDictionaryKeyCallBacks, valueCallBacks: [*c]const CFDictionaryValueCallBacks) CFDictionaryRef;
pub extern fn CFDictionaryCreateMutable(allocator: CFAllocatorRef, capacity: CFIndex, keyCallBacks: [*c]const CFDictionaryKeyCallBacks, valueCallBacks: [*c]const CFDictionaryValueCallBacks) CFMutableDictionaryRef;
pub extern fn CFDictionaryCreateMutableCopy(allocator: CFAllocatorRef, capacity: CFIndex, theDict: CFDictionaryRef) CFMutableDictionaryRef;
pub extern fn CFDictionaryGetCount(theDict: CFDictionaryRef) CFIndex;
pub extern fn CFDictionaryGetValue(theDict: CFDictionaryRef, key: ?*const anyopaque) ?*const anyopaque;
pub extern fn CFDictionaryGetKeysAndValues(theDict: CFDictionaryRef, keys: [*c]?*const anyopaque, values: [*c]?*const anyopaque) void;
pub extern fn CFDictionarySetValue(theDict: CFMutableDictionaryRef, key: ?*const anyopaque, value: ?*const anyopaque) void;
pub const __CFData = opaque {};
pub const CFDataRef = ?*const __CFData;
pub extern fn CFDataCreateWithBytesNoCopy(allocator: CFAllocatorRef, bytes: [*c]const UInt8, length: CFIndex, bytesDeallocator: CFAllocatorRef) CFDataRef;
pub extern fn CFDataGetLength(theData: CFDataRef) CFIndex;
pub extern fn CFDataGetBytePtr(theData: CFDataRef) [*c]const UInt8;
pub const __CFCharacterSet = opaque {};
pub const CFCharacterSetRef = ?*const __CFCharacterSet;
pub extern fn CFCharacterSetCreateWithCharactersInRange(alloc: CFAllocatorRef, theRange: CFRange) CFCharacterSetRef;
pub extern fn CFCharacterSetCreateWithCharactersInString(alloc: CFAllocatorRef, theString: CFStringRef) CFCharacterSetRef;
pub const CFStringEncoding = UInt32;
pub extern fn CFStringCreateWithBytes(alloc: CFAllocatorRef, bytes: [*c]const UInt8, numBytes: CFIndex, encoding: CFStringEncoding, isExternalRepresentation: Boolean) CFStringRef;
pub extern fn CFStringCreateWithCharactersNoCopy(alloc: CFAllocatorRef, chars: [*c]const UniChar, numChars: CFIndex, contentsDeallocator: CFAllocatorRef) CFStringRef;
pub extern fn CFStringCreateMutable(alloc: CFAllocatorRef, maxLength: CFIndex) CFMutableStringRef;
pub extern fn CFStringGetLength(theString: CFStringRef) CFIndex;
pub extern fn CFStringGetCString(theString: CFStringRef, buffer: [*c]u8, bufferSize: CFIndex, encoding: CFStringEncoding) Boolean;
pub extern fn CFStringGetCStringPtr(theString: CFStringRef, encoding: CFStringEncoding) [*c]const u8;
pub const CFStringCompareFlags = CFOptionFlags;
pub extern fn CFStringCompare(theString1: CFStringRef, theString2: CFStringRef, compareOptions: CFStringCompareFlags) CFComparisonResult;
pub extern fn CFStringHasPrefix(theString: CFStringRef, prefix: CFStringRef) Boolean;
pub extern fn CFStringAppendCharacters(theString: CFMutableStringRef, chars: [*c]const UniChar, numChars: CFIndex) void;
pub const CFNumberType = CFIndex;
pub const kCFNumberSInt8Type: c_int = 1;
pub const kCFNumberSInt16Type: c_int = 2;
pub const kCFNumberSInt32Type: c_int = 3;
pub const kCFNumberSInt64Type: c_int = 4;
pub const kCFNumberFloat32Type: c_int = 5;
pub const kCFNumberFloat64Type: c_int = 6;
pub const kCFNumberCharType: c_int = 7;
pub const kCFNumberShortType: c_int = 8;
pub const kCFNumberIntType: c_int = 9;
pub const kCFNumberLongType: c_int = 10;
pub const kCFNumberLongLongType: c_int = 11;
pub const kCFNumberFloatType: c_int = 12;
pub const kCFNumberDoubleType: c_int = 13;
pub const kCFNumberCFIndexType: c_int = 14;
pub const kCFNumberNSIntegerType: c_int = 15;
pub const kCFNumberCGFloatType: c_int = 16;
pub const __CFNumber = opaque {};
pub const CFNumberRef = ?*const __CFNumber;
pub extern fn CFNumberCreate(allocator: CFAllocatorRef, theType: CFNumberType, valuePtr: ?*const anyopaque) CFNumberRef;
pub extern fn CFNumberGetValue(number: CFNumberRef, theType: CFNumberType, valuePtr: ?*anyopaque) Boolean;
pub const CFURLPathStyle = CFIndex;
pub const kCFURLPOSIXPathStyle: c_int = 0;
pub const kCFURLWindowsPathStyle: c_int = 2;
pub const __CFURL = opaque {};
pub const CFURLRef = ?*const __CFURL;
pub extern fn CFURLCreateWithFileSystemPath(allocator: CFAllocatorRef, filePath: CFStringRef, pathStyle: CFURLPathStyle, isDirectory: Boolean) CFURLRef;
pub extern const kCFURLIsVolumeKey: CFStringRef;
pub extern const kCFURLIsPurgeableKey: CFStringRef;
pub const __CFAttributedString = opaque {};
pub const CFAttributedStringRef = ?*const __CFAttributedString;
pub const CFMutableAttributedStringRef = ?*__CFAttributedString;
pub extern fn CFAttributedStringCreate(alloc: CFAllocatorRef, str: CFStringRef, attributes: CFDictionaryRef) CFAttributedStringRef;
pub extern fn CFAttributedStringGetString(aStr: CFAttributedStringRef) CFStringRef;
pub extern fn CFAttributedStringGetLength(aStr: CFAttributedStringRef) CFIndex;
pub extern fn CFAttributedStringCreateMutable(alloc: CFAllocatorRef, maxLength: CFIndex) CFMutableAttributedStringRef;
pub extern fn CFAttributedStringReplaceString(aStr: CFMutableAttributedStringRef, range: CFRange, replacement: CFStringRef) void;
pub extern fn CFAttributedStringSetAttribute(aStr: CFMutableAttributedStringRef, range: CFRange, attrName: CFStringRef, value: CFTypeRef) void;

// CoreGraphics

pub const CGFloat = f64;
pub const struct_CGPoint = extern struct {
    x: CGFloat,
    y: CGFloat,
};
pub const CGPoint = struct_CGPoint;
pub const struct_CGSize = extern struct {
    width: CGFloat,
    height: CGFloat,
};
pub const CGSize = struct_CGSize;
pub const struct_CGRect = extern struct {
    origin: CGPoint,
    size: CGSize,
};
pub const CGRect = struct_CGRect;
pub const struct_CGAffineTransform = extern struct {
    a: CGFloat,
    b: CGFloat,
    c: CGFloat,
    d: CGFloat,
    tx: CGFloat,
    ty: CGFloat,
};
pub const CGAffineTransform = struct_CGAffineTransform;
pub extern fn CGRectGetWidth(rect: CGRect) CGFloat;
pub extern fn CGRectGetHeight(rect: CGRect) CGFloat;
pub extern fn CGRectIsNull(rect: CGRect) bool;
pub extern const CGAffineTransformIdentity: CGAffineTransform;
pub const struct_CGContext = opaque {};
pub const CGContextRef = ?*struct_CGContext;
pub const struct_CGColorSpace = opaque {};
pub const CGColorSpaceRef = ?*struct_CGColorSpace;
pub extern const kCGColorSpaceDisplayP3: CFStringRef;
pub extern const kCGColorSpaceSRGB: CFStringRef;
pub extern const kCGColorSpaceGenericGrayGamma2_2: CFStringRef;
pub extern const kCGColorSpaceExtendedLinearDisplayP3: CFStringRef;
pub extern const kCGColorSpaceExtendedSRGB: CFStringRef;
pub extern const kCGColorSpaceLinearSRGB: CFStringRef;
pub extern const kCGColorSpaceExtendedLinearSRGB: CFStringRef;
pub extern const kCGColorSpaceExtendedGray: CFStringRef;
pub extern const kCGColorSpaceLinearGray: CFStringRef;
pub extern const kCGColorSpaceExtendedLinearGray: CFStringRef;
pub extern fn CGColorSpaceCreateDeviceGray() ?*struct_CGColorSpace;
pub extern fn CGColorSpaceCreateDeviceRGB() ?*struct_CGColorSpace;
pub extern fn CGColorSpaceCreateWithName(name: ?*const __CFString) ?*struct_CGColorSpace;
pub extern fn CGColorSpaceRelease(space: ?*struct_CGColorSpace) void;
pub extern fn CGColorSpaceCopyPropertyList(space: CGColorSpaceRef) ?*const anyopaque;
pub const CGFontIndex = c_ushort;
pub const CGGlyph = CGFontIndex;
pub const kCGImageAlphaNone: c_int = 0;
pub const kCGImageAlphaPremultipliedLast: c_int = 1;
pub const kCGImageAlphaPremultipliedFirst: c_int = 2;
pub const kCGImageAlphaLast: c_int = 3;
pub const kCGImageAlphaFirst: c_int = 4;
pub const kCGImageAlphaNoneSkipLast: c_int = 5;
pub const kCGImageAlphaNoneSkipFirst: c_int = 6;
pub const kCGImageAlphaOnly: c_int = 7;
pub const CGBitmapInfo = u32;
pub const kCGBitmapAlphaInfoMask: c_int = 31;
pub const kCGBitmapFloatInfoMask: c_int = 3840;
pub const kCGBitmapByteOrderMask: c_int = 28672;
pub const kCGBitmapFloatComponents: c_int = 256;
pub const kCGBitmapByteOrderDefault: c_int = 0;
pub const kCGBitmapByteOrder16Little: c_int = 4096;
pub const kCGBitmapByteOrder32Little: c_int = 8192;
pub const kCGBitmapByteOrder16Big: c_int = 12288;
pub const kCGBitmapByteOrder32Big: c_int = 16384;
pub const struct_CGPath = opaque {};
pub const CGMutablePathRef = ?*struct_CGPath;
pub const CGPathRef = ?*const struct_CGPath;
pub extern fn CGPathCreateMutable() CGMutablePathRef;
pub extern fn CGPathCreateWithRect(rect: CGRect, transform: [*c]const CGAffineTransform) CGPathRef;
pub extern fn CGPathAddRect(path: ?*struct_CGPath, m: [*c]const CGAffineTransform, rect: CGRect) void;
pub extern fn CGPathGetBoundingBox(path: ?*const struct_CGPath) CGRect;
pub const CGTextDrawingMode = i32;
pub const kCGTextFill: c_int = 0;
pub const kCGTextStroke: c_int = 1;
pub const kCGTextFillStroke: c_int = 2;
pub const kCGTextInvisible: c_int = 3;
pub const kCGTextFillClip: c_int = 4;
pub const kCGTextStrokeClip: c_int = 5;
pub const kCGTextFillStrokeClip: c_int = 6;
pub const kCGTextClip: c_int = 7;
pub extern fn CGContextScaleCTM(c: ?*struct_CGContext, sx: CGFloat, sy: CGFloat) void;
pub extern fn CGContextTranslateCTM(c: ?*struct_CGContext, tx: CGFloat, ty: CGFloat) void;
pub extern fn CGContextSetLineWidth(c: ?*struct_CGContext, width: CGFloat) void;
pub extern fn CGContextFillRect(c: ?*struct_CGContext, rect: CGRect) void;
pub extern fn CGContextSetGrayFillColor(c: ?*struct_CGContext, gray: CGFloat, alpha: CGFloat) void;
pub extern fn CGContextSetGrayStrokeColor(c: ?*struct_CGContext, gray: CGFloat, alpha: CGFloat) void;
pub extern fn CGContextSetRGBFillColor(c: ?*struct_CGContext, red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) void;
pub extern fn CGContextSetRGBStrokeColor(c: ?*struct_CGContext, red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) void;
pub extern fn CGContextSetTextPosition(c: ?*struct_CGContext, x: CGFloat, y: CGFloat) void;
pub extern fn CGContextSetTextMatrix(c: ?*struct_CGContext, t: CGAffineTransform) void;
pub extern fn CGContextSetTextDrawingMode(c: ?*struct_CGContext, mode: CGTextDrawingMode) void;
pub extern fn CGContextRelease(c: ?*struct_CGContext) void;
pub extern fn CGContextSetShouldAntialias(c: ?*struct_CGContext, shouldAntialias: bool) void;
pub extern fn CGContextSetAllowsAntialiasing(c: ?*struct_CGContext, allowsAntialiasing: bool) void;
pub extern fn CGContextSetShouldSmoothFonts(c: ?*struct_CGContext, shouldSmoothFonts: bool) void;
pub extern fn CGContextSetAllowsFontSmoothing(c: ?*struct_CGContext, allowsFontSmoothing: bool) void;
pub extern fn CGContextSetShouldSubpixelPositionFonts(c: ?*struct_CGContext, shouldSubpixelPositionFonts: bool) void;
pub extern fn CGContextSetAllowsFontSubpixelPositioning(c: ?*struct_CGContext, allowsFontSubpixelPositioning: bool) void;
pub extern fn CGContextSetShouldSubpixelQuantizeFonts(c: ?*struct_CGContext, shouldSubpixelQuantizeFonts: bool) void;
pub extern fn CGContextSetAllowsFontSubpixelQuantization(c: ?*struct_CGContext, allowsFontSubpixelQuantization: bool) void;
pub extern fn CGBitmapContextCreate(data: ?*anyopaque, width: usize, height: usize, bitsPerComponent: usize, bytesPerRow: usize, space: ?*struct_CGColorSpace, bitmapInfo: CGBitmapInfo) ?*struct_CGContext;
pub const CGDirectDisplayID = u32;

// CoreText

pub extern const kCTFontSymbolicTrait: CFStringRef;
pub extern const kCTFontWeightTrait: CFStringRef;
pub extern const kCTFontWidthTrait: CFStringRef;
pub extern const kCTFontSlantTrait: CFStringRef;
pub const CTFontSymbolicTraits = u32;
pub const kCTFontTraitExpanded: c_uint = 32;
pub const kCTFontTraitMonoSpace: c_uint = 1024;
pub const __CTFontDescriptor = opaque {};
pub const CTFontDescriptorRef = ?*const __CTFontDescriptor;
pub extern const kCTFontURLAttribute: CFStringRef;
pub extern const kCTFontNameAttribute: CFStringRef;
pub extern const kCTFontDisplayNameAttribute: CFStringRef;
pub extern const kCTFontFamilyNameAttribute: CFStringRef;
pub extern const kCTFontStyleNameAttribute: CFStringRef;
pub extern const kCTFontTraitsAttribute: CFStringRef;
pub extern const kCTFontVariationAttribute: CFStringRef;
pub extern const kCTFontVariationAxesAttribute: CFStringRef;
pub extern const kCTFontSizeAttribute: CFStringRef;
pub extern const kCTFontMatrixAttribute: CFStringRef;
pub extern const kCTFontCascadeListAttribute: CFStringRef;
pub extern const kCTFontCharacterSetAttribute: CFStringRef;
pub extern const kCTFontLanguagesAttribute: CFStringRef;
pub extern const kCTFontBaselineAdjustAttribute: CFStringRef;
pub extern const kCTFontMacintoshEncodingsAttribute: CFStringRef;
pub extern const kCTFontOpenTypeFeatureTag: CFStringRef;
pub extern const kCTFontOpenTypeFeatureValue: CFStringRef;
pub extern const kCTFontFeaturesAttribute: CFStringRef;
pub extern const kCTFontFeatureSettingsAttribute: CFStringRef;
pub extern const kCTFontFixedAdvanceAttribute: CFStringRef;
pub extern const kCTFontOrientationAttribute: CFStringRef;
pub const CTFontOrientation = u32;
pub const kCTFontOrientationDefault: c_int = 0;
pub const kCTFontOrientationHorizontal: c_int = 1;
pub const kCTFontOrientationVertical: c_int = 2;
pub extern const kCTFontFormatAttribute: CFStringRef;
pub extern const kCTFontRegistrationScopeAttribute: CFStringRef;
pub extern const kCTFontPriorityAttribute: CFStringRef;
pub extern const kCTFontEnabledAttribute: CFStringRef;
pub extern const kCTFontDownloadableAttribute: CFStringRef;
pub extern const kCTFontDownloadedAttribute: CFStringRef;
pub extern fn CTFontDescriptorCreateWithNameAndSize(name: CFStringRef, size: CGFloat) CTFontDescriptorRef;
pub extern fn CTFontDescriptorCreateWithAttributes(attributes: CFDictionaryRef) CTFontDescriptorRef;
pub extern fn CTFontDescriptorCreateCopyWithAttributes(original: CTFontDescriptorRef, attributes: CFDictionaryRef) CTFontDescriptorRef;
pub extern fn CTFontDescriptorCreateCopyWithVariation(original: CTFontDescriptorRef, variationIdentifier: CFNumberRef, variationValue: CGFloat) CTFontDescriptorRef;
pub extern fn CTFontDescriptorCopyAttributes(descriptor: CTFontDescriptorRef) CFDictionaryRef;
pub extern fn CTFontDescriptorCopyAttribute(descriptor: CTFontDescriptorRef, attribute: CFStringRef) ?*const anyopaque;
pub const __CTFont = opaque {};
pub const CTFontRef = ?*const __CTFont;
pub extern fn CTFontCreateWithName(name: CFStringRef, size: CGFloat, matrix: [*c]const CGAffineTransform) CTFontRef;
pub extern fn CTFontCreateWithFontDescriptor(descriptor: CTFontDescriptorRef, size: CGFloat, matrix: [*c]const CGAffineTransform) CTFontRef;
pub extern fn CTFontCreateCopyWithAttributes(font: CTFontRef, size: CGFloat, matrix: [*c]const CGAffineTransform, attributes: ?*const __CTFontDescriptor) CTFontRef;
pub extern fn CTFontCreateForString(currentFont: CTFontRef, string: CFStringRef, range: CFRange) CTFontRef;
pub extern fn CTFontCopyFontDescriptor(font: CTFontRef) CTFontDescriptorRef;
pub extern fn CTFontCopyAttribute(font: CTFontRef, attribute: CFStringRef) ?*const anyopaque;
pub extern fn CTFontGetSize(font: CTFontRef) CGFloat;
pub extern fn CTFontGetSymbolicTraits(font: CTFontRef) CTFontSymbolicTraits;
pub extern fn CTFontCopyDefaultCascadeListForLanguages(font: CTFontRef, languagePrefList: ?*const __CFArray) ?*const __CFArray;
pub extern fn CTFontCopyPostScriptName(font: CTFontRef) CFStringRef;
pub extern fn CTFontCopyFamilyName(font: CTFontRef) CFStringRef;
pub extern fn CTFontCopyDisplayName(font: CTFontRef) CFStringRef;
pub extern fn CTFontGetGlyphsForCharacters(font: CTFontRef, characters: [*c]const UniChar, glyphs: [*c]CGGlyph, count: CFIndex) bool;
pub extern fn CTFontGetAscent(font: CTFontRef) CGFloat;
pub extern fn CTFontGetDescent(font: CTFontRef) CGFloat;
pub extern fn CTFontGetLeading(font: CTFontRef) CGFloat;
pub extern fn CTFontGetUnitsPerEm(font: CTFontRef) c_uint;
pub extern fn CTFontGetGlyphCount(font: CTFontRef) CFIndex;
pub extern fn CTFontGetBoundingBox(font: CTFontRef) CGRect;
pub extern fn CTFontGetUnderlinePosition(font: CTFontRef) CGFloat;
pub extern fn CTFontGetUnderlineThickness(font: CTFontRef) CGFloat;
pub extern fn CTFontGetCapHeight(font: CTFontRef) CGFloat;
pub extern fn CTFontGetXHeight(font: CTFontRef) CGFloat;
pub extern fn CTFontGetBoundingRectsForGlyphs(font: CTFontRef, orientation: CTFontOrientation, glyphs: [*c]const CGGlyph, boundingRects: [*c]CGRect, count: CFIndex) CGRect;
pub extern fn CTFontGetAdvancesForGlyphs(font: CTFontRef, orientation: CTFontOrientation, glyphs: [*c]const CGGlyph, advances: [*c]CGSize, count: CFIndex) f64;
pub extern fn CTFontCreatePathForGlyph(font: CTFontRef, glyph: CGGlyph, matrix: [*c]const CGAffineTransform) ?*const struct_CGPath;
pub extern const kCTFontVariationAxisIdentifierKey: CFStringRef;
pub extern const kCTFontVariationAxisMinimumValueKey: CFStringRef;
pub extern const kCTFontVariationAxisMaximumValueKey: CFStringRef;
pub extern const kCTFontVariationAxisDefaultValueKey: CFStringRef;
pub extern const kCTFontVariationAxisNameKey: CFStringRef;
pub extern const kCTFontVariationAxisHiddenKey: CFStringRef;
pub extern fn CTFontCopyFeatures(font: CTFontRef) ?*const __CFArray;
pub const kCTFontTableOS2: c_int = 1330851634;
pub const kCTFontTableSVG: c_int = 1398163232;
pub const kCTFontTableHead: c_int = 1751474532;
pub const kCTFontTableHhea: c_int = 1751672161;
pub const kCTFontTablePost: c_int = 1886352244;
pub const CTFontTableTag = FourCharCode;
pub const CTFontTableOptions = u32;
pub const kCTFontTableOptionNoOptions: c_int = 0;
pub extern fn CTFontCopyTable(font: CTFontRef, table: CTFontTableTag, options: CTFontTableOptions) ?*const __CFData;
pub extern fn CTFontDrawGlyphs(font: CTFontRef, glyphs: [*c]const CGGlyph, positions: [*c]const CGPoint, count: usize, context: CGContextRef) void;
pub const __CTFontCollection = opaque {};
pub const CTFontCollectionRef = ?*const __CTFontCollection;
pub extern fn CTFontCollectionCreateFromAvailableFonts(options: ?*const __CFDictionary) CTFontCollectionRef;
pub extern fn CTFontCollectionCreateWithFontDescriptors(queryDescriptors: ?*const __CFArray, options: ?*const __CFDictionary) CTFontCollectionRef;
pub extern fn CTFontCollectionCreateMatchingFontDescriptors(collection: CTFontCollectionRef) ?*const __CFArray;
pub extern fn CTFontManagerCreateFontDescriptorsFromURL(fileURL: CFURLRef) ?*const __CFArray;
pub extern fn CTFontManagerCreateFontDescriptorFromData(data: CFDataRef) ?*const __CTFontDescriptor;
pub extern fn CTFontManagerCreateFontDescriptorsFromData(data: CFDataRef) CFArrayRef;
pub const __CTFrame = opaque {};
pub const CTFrameRef = ?*const __CTFrame;
pub extern fn CTFrameGetLines(frame: CTFrameRef) CFArrayRef;
pub extern fn CTFrameGetLineOrigins(frame: CTFrameRef, range: CFRange, origins: [*c]CGPoint) void;
pub const __CTLine = opaque {};
pub const CTLineRef = ?*const __CTLine;
pub const CTLineBoundsOptions = CFOptionFlags;
pub const kCTLineBoundsExcludeTypographicShifts: c_int = 2;
pub const kCTLineBoundsUseOpticalBounds: c_int = 16;
pub extern fn CTLineCreateWithAttributedString(attrString: CFAttributedStringRef) CTLineRef;
pub extern fn CTLineGetGlyphCount(line: CTLineRef) CFIndex;
pub extern fn CTLineGetGlyphRuns(line: CTLineRef) CFArrayRef;
pub extern fn CTLineGetTypographicBounds(line: CTLineRef, ascent: [*c]CGFloat, descent: [*c]CGFloat, leading: [*c]CGFloat) f64;
pub extern fn CTLineGetBoundsWithOptions(line: CTLineRef, options: CTLineBoundsOptions) CGRect;
pub const __CTTypesetter = opaque {};
pub const CTTypesetterRef = ?*const __CTTypesetter;
pub extern const kCTTypesetterOptionForcedEmbeddingLevel: CFStringRef;
pub extern fn CTTypesetterCreateWithAttributedStringAndOptions(string: CFAttributedStringRef, options: ?*const __CFDictionary) ?*const __CTTypesetter;
pub extern fn CTTypesetterCreateLine(typesetter: CTTypesetterRef, stringRange: CFRange) CTLineRef;
pub const __CTFramesetter = opaque {};
pub const CTFramesetterRef = ?*const __CTFramesetter;
pub extern fn CTFramesetterCreateWithAttributedString(attrString: CFAttributedStringRef) CTFramesetterRef;
pub extern fn CTFramesetterCreateFrame(framesetter: CTFramesetterRef, stringRange: CFRange, path: CGPathRef, frameAttributes: ?*const __CFDictionary) CTFrameRef;
pub const __CTParagraphStyle = opaque {};
pub const CTParagraphStyleRef = ?*const __CTParagraphStyle;
pub const CTParagraphStyleSpecifier = u32;
pub const struct_CTParagraphStyleSetting = extern struct {
    spec: CTParagraphStyleSpecifier,
    valueSize: usize,
    value: ?*const anyopaque,
};
pub const CTParagraphStyleSetting = struct_CTParagraphStyleSetting;
pub extern fn CTParagraphStyleCreate(settings: [*c]const CTParagraphStyleSetting, settingCount: usize) CTParagraphStyleRef;
pub const __CTRun = opaque {};
pub const CTRunRef = ?*const __CTRun;
pub const CTRunStatus = u32;
pub extern fn CTRunGetGlyphCount(run: CTRunRef) CFIndex;
pub extern fn CTRunGetStatus(run: CTRunRef) CTRunStatus;
pub extern fn CTRunGetGlyphsPtr(run: CTRunRef) [*c]const CGGlyph;
pub extern fn CTRunGetGlyphs(run: CTRunRef, range: CFRange, buffer: [*c]CGGlyph) void;
pub extern fn CTRunGetPositionsPtr(run: CTRunRef) [*c]const CGPoint;
pub extern fn CTRunGetPositions(run: CTRunRef, range: CFRange, buffer: [*c]CGPoint) void;
pub extern fn CTRunGetAdvancesPtr(run: CTRunRef) [*c]const CGSize;
pub extern fn CTRunGetAdvances(run: CTRunRef, range: CFRange, buffer: [*c]CGSize) void;
pub extern fn CTRunGetStringIndicesPtr(run: CTRunRef) [*c]const CFIndex;
pub extern fn CTRunGetStringIndices(run: CTRunRef, range: CFRange, buffer: [*c]CFIndex) void;
pub extern const kCTFontAttributeName: CFStringRef;
pub extern const kCTParagraphStyleAttributeName: CFStringRef;
pub extern const kCTWritingDirectionAttributeName: CFStringRef;

// CoreVideo

pub const CVOptionFlags = u64;
pub const struct_CVSMPTETime = extern struct {
    subframes: SInt16,
    subframeDivisor: SInt16,
    counter: UInt32,
    type: UInt32,
    flags: UInt32,
    hours: SInt16,
    minutes: SInt16,
    seconds: SInt16,
    frames: SInt16,
};
pub const CVSMPTETime = struct_CVSMPTETime;
pub const CVTimeStamp = extern struct {
    version: u32,
    videoTimeScale: i32,
    videoTime: i64,
    hostTime: u64,
    rateScalar: f64,
    videoRefreshPeriod: i64,
    smpteTime: CVSMPTETime,
    flags: u64,
    reserved: u64,
};
pub const CVReturn = i32;
pub const kCVReturnSuccess: c_int = 0;
pub const __CVDisplayLink = opaque {};
pub extern fn CVDisplayLinkCreateWithActiveCGDisplays(displayLinkOut: [*c]?*__CVDisplayLink) CVReturn;
pub extern fn CVDisplayLinkSetCurrentCGDisplay(displayLink: ?*__CVDisplayLink, displayID: CGDirectDisplayID) CVReturn;
pub extern fn CVDisplayLinkSetOutputCallback(displayLink: ?*__CVDisplayLink, callback: ?*const fn (displayLink: ?*__CVDisplayLink, inNow: [*c]const CVTimeStamp, inOutputTime: [*c]const CVTimeStamp, flagsIn: CVOptionFlags, flagsOut: [*c]CVOptionFlags, displayLinkContext: ?*anyopaque) callconv(.c) CVReturn, userInfo: ?*anyopaque) CVReturn;
pub extern fn CVDisplayLinkStart(displayLink: ?*__CVDisplayLink) CVReturn;
pub extern fn CVDisplayLinkStop(displayLink: ?*__CVDisplayLink) CVReturn;
pub extern fn CVDisplayLinkIsRunning(displayLink: ?*__CVDisplayLink) Boolean;
pub extern fn CVDisplayLinkRelease(displayLink: ?*__CVDisplayLink) void;
pub const kCVPixelFormatType_1Monochrome: c_int = 1;
pub const kCVPixelFormatType_2Indexed: c_int = 2;
pub const kCVPixelFormatType_4Indexed: c_int = 4;
pub const kCVPixelFormatType_8Indexed: c_int = 8;
pub const kCVPixelFormatType_1IndexedGray_WhiteIsZero: c_int = 33;
pub const kCVPixelFormatType_2IndexedGray_WhiteIsZero: c_int = 34;
pub const kCVPixelFormatType_4IndexedGray_WhiteIsZero: c_int = 36;
pub const kCVPixelFormatType_8IndexedGray_WhiteIsZero: c_int = 40;
pub const kCVPixelFormatType_16BE555: c_int = 16;
pub const kCVPixelFormatType_16LE555: c_int = 1278555445;
pub const kCVPixelFormatType_16LE5551: c_int = 892679473;
pub const kCVPixelFormatType_16BE565: c_int = 1110783541;
pub const kCVPixelFormatType_16LE565: c_int = 1278555701;
pub const kCVPixelFormatType_24RGB: c_int = 24;
pub const kCVPixelFormatType_24BGR: c_int = 842285639;
pub const kCVPixelFormatType_32ARGB: c_int = 32;
pub const kCVPixelFormatType_32BGRA: c_int = 1111970369;
pub const kCVPixelFormatType_32ABGR: c_int = 1094862674;
pub const kCVPixelFormatType_32RGBA: c_int = 1380401729;
pub const kCVPixelFormatType_64ARGB: c_int = 1647719521;
pub const kCVPixelFormatType_64RGBALE: c_int = 1815491698;
pub const kCVPixelFormatType_48RGB: c_int = 1647589490;
pub const kCVPixelFormatType_32AlphaGray: c_int = 1647522401;
pub const kCVPixelFormatType_16Gray: c_int = 1647392359;
pub const kCVPixelFormatType_30RGB: c_int = 1378955371;
pub const kCVPixelFormatType_30RGB_r210: c_int = 1915892016;
pub const kCVPixelFormatType_422YpCbCr8: c_int = 846624121;
pub const kCVPixelFormatType_4444YpCbCrA8: c_int = 1983131704;
pub const kCVPixelFormatType_4444YpCbCrA8R: c_int = 1916022840;
pub const kCVPixelFormatType_4444AYpCbCr8: c_int = 2033463352;
pub const kCVPixelFormatType_4444AYpCbCr16: c_int = 2033463606;
pub const kCVPixelFormatType_4444AYpCbCrFloat: c_int = 1916036716;
pub const kCVPixelFormatType_444YpCbCr8: c_int = 1983066168;
pub const kCVPixelFormatType_422YpCbCr16: c_int = 1983000886;
pub const kCVPixelFormatType_422YpCbCr10: c_int = 1983000880;
pub const kCVPixelFormatType_444YpCbCr10: c_int = 1983131952;
pub const kCVPixelFormatType_420YpCbCr8Planar: c_int = 2033463856;
pub const kCVPixelFormatType_420YpCbCr8PlanarFullRange: c_int = 1714696752;
pub const kCVPixelFormatType_422YpCbCr_4A_8BiPlanar: c_int = 1630697081;
pub const kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange: c_int = 875704438;
pub const kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: c_int = 875704422;
pub const kCVPixelFormatType_422YpCbCr8BiPlanarVideoRange: c_int = 875704950;
pub const kCVPixelFormatType_422YpCbCr8BiPlanarFullRange: c_int = 875704934;
pub const kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange: c_int = 875836534;
pub const kCVPixelFormatType_444YpCbCr8BiPlanarFullRange: c_int = 875836518;
pub const kCVPixelFormatType_422YpCbCr8_yuvs: c_int = 2037741171;
pub const kCVPixelFormatType_422YpCbCr8FullRange: c_int = 2037741158;
pub const kCVPixelFormatType_OneComponent8: c_int = 1278226488;
pub const kCVPixelFormatType_TwoComponent8: c_int = 843264056;
pub const kCVPixelFormatType_30RGBLEPackedWideGamut: c_int = 1999843442;
pub const kCVPixelFormatType_ARGB2101010LEPacked: c_int = 1815162994;
pub const kCVPixelFormatType_40ARGBLEWideGamut: c_int = 1999908961;
pub const kCVPixelFormatType_40ARGBLEWideGamutPremultiplied: c_int = 1999908973;
pub const kCVPixelFormatType_OneComponent10: c_int = 1278226736;
pub const kCVPixelFormatType_OneComponent12: c_int = 1278226738;
pub const kCVPixelFormatType_OneComponent16: c_int = 1278226742;
pub const kCVPixelFormatType_TwoComponent16: c_int = 843264310;
pub const kCVPixelFormatType_OneComponent16Half: c_int = 1278226536;
pub const kCVPixelFormatType_OneComponent32Float: c_int = 1278226534;
pub const kCVPixelFormatType_TwoComponent16Half: c_int = 843264104;
pub const kCVPixelFormatType_TwoComponent32Float: c_int = 843264102;
pub const kCVPixelFormatType_64RGBAHalf: c_int = 1380411457;
pub const kCVPixelFormatType_128RGBAFloat: c_int = 1380410945;
pub const kCVPixelFormatType_14Bayer_GRBG: c_int = 1735549492;
pub const kCVPixelFormatType_14Bayer_RGGB: c_int = 1919379252;
pub const kCVPixelFormatType_14Bayer_BGGR: c_int = 1650943796;
pub const kCVPixelFormatType_14Bayer_GBRG: c_int = 1734505012;
pub const kCVPixelFormatType_DisparityFloat16: c_int = 1751411059;
pub const kCVPixelFormatType_DisparityFloat32: c_int = 1717856627;
pub const kCVPixelFormatType_DepthFloat16: c_int = 1751410032;
pub const kCVPixelFormatType_DepthFloat32: c_int = 1717855600;
pub const kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange: c_int = 2016686640;
pub const kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange: c_int = 2016686642;
pub const kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange: c_int = 2016687156;
pub const kCVPixelFormatType_420YpCbCr10BiPlanarFullRange: c_int = 2019963440;
pub const kCVPixelFormatType_422YpCbCr10BiPlanarFullRange: c_int = 2019963442;
pub const kCVPixelFormatType_444YpCbCr10BiPlanarFullRange: c_int = 2019963956;
pub const kCVPixelFormatType_420YpCbCr8VideoRange_8A_TriPlanar: c_int = 1982882104;
pub const kCVPixelFormatType_16VersatileBayer: c_int = 1651519798;
pub const kCVPixelFormatType_64RGBA_DownscaledProResRAW: c_int = 1651521076;
pub const kCVPixelFormatType_422YpCbCr16BiPlanarVideoRange: c_int = 1937125938;
pub const kCVPixelFormatType_444YpCbCr16BiPlanarVideoRange: c_int = 1937126452;
pub const kCVPixelFormatType_444YpCbCr16VideoRange_16A_TriPlanar: c_int = 1932812659;

// IOSurface

pub const __IOSurface = opaque {};
pub const IOSurfaceRef = ?*__IOSurface;
pub const IOSurfaceLockOptions = u32;
pub const kIOSurfacePurgeableEmpty: c_int = 2;
pub extern const kIOSurfaceWidth: CFStringRef;
pub extern const kIOSurfaceHeight: CFStringRef;
pub extern const kIOSurfaceBytesPerElement: CFStringRef;
pub extern const kIOSurfacePixelFormat: CFStringRef;
pub extern fn IOSurfaceCreate(properties: CFDictionaryRef) ?*__IOSurface;
pub extern fn IOSurfaceLock(buffer: IOSurfaceRef, options: IOSurfaceLockOptions, seed: [*c]u32) kern_return_t;
pub extern fn IOSurfaceUnlock(buffer: IOSurfaceRef, options: IOSurfaceLockOptions, seed: [*c]u32) kern_return_t;
pub extern fn IOSurfaceGetAllocSize(buffer: IOSurfaceRef) usize;
pub extern fn IOSurfaceGetWidth(buffer: IOSurfaceRef) usize;
pub extern fn IOSurfaceGetHeight(buffer: IOSurfaceRef) usize;
pub extern fn IOSurfaceGetBytesPerElement(buffer: IOSurfaceRef) usize;
pub extern fn IOSurfaceGetBytesPerRow(buffer: IOSurfaceRef) usize;
pub extern fn IOSurfaceGetBaseAddress(buffer: IOSurfaceRef) ?*anyopaque;
pub extern fn IOSurfaceGetElementWidth(buffer: IOSurfaceRef) usize;
pub extern fn IOSurfaceGetElementHeight(buffer: IOSurfaceRef) usize;
pub extern fn IOSurfaceGetPixelFormat(buffer: IOSurfaceRef) OSType;
pub extern const kIOSurfaceColorSpace: CFStringRef;
pub extern fn IOSurfaceSetValue(buffer: IOSurfaceRef, key: CFStringRef, value: CFTypeRef) void;
pub extern fn IOSurfaceSetPurgeable(buffer: IOSurfaceRef, newState: u32, oldState: [*c]u32) kern_return_t;

// Dispatch

pub const dispatch_queue_s = opaque {};
pub const dispatch_queue_t = ?*dispatch_queue_s;
pub const dispatch_queue_serial_t = dispatch_queue_t;
pub const dispatch_queue_main_t = dispatch_queue_serial_t;
pub extern var _dispatch_main_q: dispatch_queue_s;
pub inline fn dispatch_get_main_queue() dispatch_queue_main_t {
    return &_dispatch_main_q;
}
pub const dispatch_function_t = ?*const fn (?*anyopaque) callconv(.c) void;
pub extern fn dispatch_async_f(queue: dispatch_queue_t, context: ?*anyopaque, work: dispatch_function_t) void;
pub const DISPATCH_DATA_DESTRUCTOR_DEFAULT = @as(?*anyopaque, null);

// Logging

pub const struct_os_log_s = opaque {};
pub const os_log_t = ?*struct_os_log_s;
pub const os_log_type_t = u8;
pub const OS_LOG_TYPE_DEFAULT: c_int = 0;
pub const OS_LOG_TYPE_INFO: c_int = 1;
pub const OS_LOG_TYPE_DEBUG: c_int = 2;
pub const OS_LOG_TYPE_ERROR: c_int = 16;
pub const OS_LOG_TYPE_FAULT: c_int = 17;
pub extern fn os_log_create(subsystem: [*c]const u8, category: [*c]const u8) os_log_t;
pub extern fn os_log_type_enabled(oslog: os_log_t, @"type": os_log_type_t) bool;
pub extern fn _os_log_impl(dso: ?*anyopaque, log: os_log_t, @"type": os_log_type_t, format: [*c]const u8, buf: [*c]u8, size: u32) void;
pub const os_signpost_id_t = u64;
pub const os_signpost_type_t = u8;
pub extern fn os_signpost_id_make_with_pointer(log: os_log_t, ptr: ?*const anyopaque) os_signpost_id_t;
pub extern fn os_signpost_id_generate(log: os_log_t) os_signpost_id_t;
pub extern fn os_signpost_enabled(log: os_log_t) bool;
pub extern fn _os_signpost_emit_with_name_impl(
    dso: ?*anyopaque,
    log: os_log_t,
    @"type": os_signpost_type_t,
    spid: os_signpost_id_t,
    name: [*c]const u8,
    format: [*c]const u8,
    buf: [*c]u8,
    size: u32,
) void;
