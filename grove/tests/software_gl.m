// For CI only. GLFW asks for a hardware OpenGL renderer, which every Mac has but
// a hosted virtual machine may not. Loaded with DYLD_INSERT_LIBRARIES, this drops
// that one requirement so that the editor's window can be tested there too.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>

static id (*original)(id, SEL, const NSOpenGLPixelFormatAttribute *);

static id without_hardware(id self, SEL sel, const NSOpenGLPixelFormatAttribute *in) {
	NSOpenGLPixelFormatAttribute out[64];
	int n = 0;
	for (int i = 0; in[i] && n < 63; i++) {
		NSOpenGLPixelFormatAttribute a = in[i];
		if (a == NSOpenGLPFAAccelerated) continue;
		if (a == NSOpenGLPFASampleBuffers || a == NSOpenGLPFASamples) { i++; continue; }
		out[n++] = a;
		// These carry a value, which must not be mistaken for a name.
		if (a == NSOpenGLPFAAuxBuffers || a == NSOpenGLPFAColorSize || a == NSOpenGLPFAAlphaSize || a == NSOpenGLPFADepthSize ||
		    a == NSOpenGLPFAStencilSize || a == NSOpenGLPFAAccumSize || a == NSOpenGLPFAOpenGLProfile) out[n++] = in[++i];
	}
	out[n] = 0;
	return original(self, sel, out);
}

__attribute__((constructor)) static void install(void) {
	Method m = class_getInstanceMethod([NSOpenGLPixelFormat class], @selector(initWithAttributes:));
	original = (void *)method_setImplementation(m, (IMP)without_hardware);
}
