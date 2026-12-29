#import "language_font.h"

#import <dispatch/dispatch.h>

// viva_text_language is the BCP 47 tag viva_text_set_language last named, "" for
// the system's own language. A plain C buffer read under the shaping the engine
// serializes.
static char viva_text_language[128] = "";

int viva_text_set_language(const char *language) {
    char next[sizeof(viva_text_language)] = "";
    if (language != NULL) {
        strncpy(next, language, sizeof(next) - 1);
        next[sizeof(next) - 1] = '\0';
    }
    if (strcmp(next, viva_text_language) == 0) {
        return 0;
    }
    strcpy(viva_text_language, next);
    return 1;
}

// viva_language_cascades caches the cascade list CoreText derives for a font's
// PostScript name and the text language: a language's fallback list is asked for
// every time a line is shaped, and deriving it again per line is wasted work. The
// list is keyed by the face and the language, so a change of either misses.
static NSMutableDictionary<NSString *, NSArray *> *viva_language_cascades;
static NSArray<NSString *> *viva_interface_fallbacks;
static NSArray *viva_interface_fallback_descs;
static NSObject *viva_language_cascade_lock(void) {
    static NSObject *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [[NSObject alloc] init]; });
    return lock;
}

int viva_text_set_interface_fallbacks(const char *const *names, int count) {
    @autoreleasepool {
        NSMutableArray<NSString *> *next = [NSMutableArray arrayWithCapacity:(count > 0 ? (NSUInteger)count : 0)];
        for (int i = 0; i < count; i++) {
            if (names == NULL || names[i] == NULL || names[i][0] == '\0') {
                continue;
            }
            NSString *family = [NSString stringWithUTF8String:names[i]];
            if (family == nil || family.length == 0 || [next containsObject:family]) {
                continue;
            }
            [next addObject:family];
        }
        @synchronized(viva_language_cascade_lock()) {
            NSArray<NSString *> *current = viva_interface_fallbacks != nil ? viva_interface_fallbacks : @[];
            if ([current isEqualToArray:next]) {
                return 0;
            }
            [viva_interface_fallbacks release];
            [viva_interface_fallback_descs release];
            if (next.count == 0) {
                viva_interface_fallbacks = nil;
                viva_interface_fallback_descs = nil;
            } else {
                viva_interface_fallbacks = [next copy];
                NSMutableArray *descs = [[NSMutableArray alloc] initWithCapacity:next.count];
                for (NSString *family in next) {
                    NSDictionary *attrs = @{(__bridge NSString *)kCTFontFamilyNameAttribute: family};
                    CTFontDescriptorRef desc = CTFontDescriptorCreateWithAttributes((__bridge CFDictionaryRef)attrs);
                    if (desc != NULL) {
                        [descs addObject:(__bridge id)desc];
                        CFRelease(desc);
                    }
                }
                viva_interface_fallback_descs = descs;
            }
            return 1;
        }
    }
}

NSArray *viva_interface_fallback_descriptors(void) {
    @synchronized(viva_language_cascade_lock()) {
        return [[viva_interface_fallback_descs retain] autorelease];
    }
}

// viva_language_cascade returns the default fallback fonts CoreText picks for
// font's face at viva_text_language, in preference order, or nil without a
// language or a cascade. The list is retained by the cache: the caller does not
// release it.
NSArray *viva_language_cascade(CTFontRef font) {
    if (font == NULL || viva_text_language[0] == '\0') {
        return nil;
    }
    NSString *language = [NSString stringWithUTF8String:viva_text_language];
    if (language == nil) {
        return nil;
    }
    CFStringRef postscript = CTFontCopyPostScriptName(font);
    if (postscript == NULL) {
        return nil;
    }
    NSString *key = [NSString stringWithFormat:@"%@\n%@", (NSString *)postscript, language];
    CFRelease(postscript);
    @synchronized(viva_language_cascade_lock()) {
        NSArray *known = [viva_language_cascades objectForKey:key];
        if (known != nil) {
            return known;
        }
        CFArrayRef list = CTFontCopyDefaultCascadeListForLanguages(font, (CFArrayRef)[NSArray arrayWithObject:language]);
        if (list == NULL) {
            return nil;
        }
        NSArray *cascade = (NSArray *)list;
        if (cascade.count == 0) {
            [cascade release];
            return nil;
        }
        if (viva_language_cascades == nil) {
            viva_language_cascades = [[NSMutableDictionary alloc] init];
        }
        [viva_language_cascades setObject:cascade forKey:key];
        [cascade release];
        return [viva_language_cascades objectForKey:key];
    }
}

// viva_language_font copies base with the configured interface fallbacks and the
// cascade list for viva_text_language as its font fallback, taking explicit
// fallbacks and the application's language over the system's. It consumes base's
// reference and returns a retained font: the copy, or base when neither is set.
CTFontRef viva_language_font(CTFontRef base) {
    if (base == NULL) {
        return NULL;
    }
    NSArray *interfaceFallbacks = viva_interface_fallback_descriptors();
    NSArray *languageCascade = viva_language_cascade(base);
    if (interfaceFallbacks.count == 0 && languageCascade == nil) {
        return base;
    }
    NSArray *cascade = languageCascade;
    if (interfaceFallbacks.count > 0) {
        NSMutableArray *combined = [NSMutableArray arrayWithArray:interfaceFallbacks];
        if (languageCascade != nil) {
            [combined addObjectsFromArray:languageCascade];
        }
        cascade = combined;
    }
    CTFontDescriptorRef descriptor = CTFontCopyFontDescriptor(base);
    if (descriptor == NULL) {
        return base;
    }
    NSDictionary *attributes = [NSDictionary dictionaryWithObject:cascade forKey:(__bridge NSString *)kCTFontCascadeListAttribute];
    CTFontDescriptorRef stacked = CTFontDescriptorCreateCopyWithAttributes(descriptor, (CFDictionaryRef)attributes);
    CFRelease(descriptor);
    if (stacked == NULL) {
        return base;
    }
    CTFontRef copy = CTFontCreateCopyWithAttributes(base, CTFontGetSize(base), NULL, stacked);
    CFRelease(stacked);
    if (copy == NULL) {
        return base;
    }
    CFRelease(base);
    return copy;
}

void viva_language_forget(void) {
    @synchronized(viva_language_cascade_lock()) {
        [viva_language_cascades release];
        viva_language_cascades = nil;
    }
}
