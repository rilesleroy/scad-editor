#+build darwin
package platform

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"

foreign import libSystem "system:System"

foreign libSystem {
	_NSConcreteGlobalBlock: intrinsics.objc_class
}

BLOCK_IS_GLOBAL :: 1 << 28

Block_Descriptor :: struct {
	reserved: uint,
	size:     uint,
}

Block :: struct {
	isa:        rawptr,
	flags:      i32,
	reserved:   i32,
	invoke:     rawptr,
	descriptor: ^Block_Descriptor,
	user:       rawptr,
}

block_descriptor := Block_Descriptor {
	size = size_of(Block),
}

block_make :: proc(invoke: rawptr, user: rawptr = nil) -> Block {
	return {
		isa = &_NSConcreteGlobalBlock,
		flags = BLOCK_IS_GLOBAL,
		invoke = invoke,
		descriptor = &block_descriptor,
		user = user,
	}
}

ns_string :: proc(text: string) -> ^NS.String {
	s := NS.String.alloc()->initWithBytes(raw_data(text), NS.UInteger(len(text)), NS.UTF8StringEncoding)
	return (^NS.String)(s->autorelease())
}

odin_string :: proc(s: ^NS.String) -> string {
	return string(s->UTF8String()) if s != nil else ""
}
