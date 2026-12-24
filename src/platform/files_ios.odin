#+build darwin:ios
package platform

import "base:intrinsics"
import "base:runtime"
import "core:os"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import UI "vendor:darwin/UIKit"
import sdl "vendor:sdl3"

foreign import UTType_Framework "system:UniformTypeIdentifiers.framework"

foreign UTType_Framework {
	UTTypeItem: ^NS.Object
}

picker_delegate: ^UI.DocumentPickerDelegate

root_controller :: proc() -> ^UI.ViewController {
	window := (^UI.Window)(sdl.GetPointerProperty(sdl.GetWindowProperties(win.window), sdl.PROP_WINDOW_UIKIT_WINDOW_POINTER, nil))
	return window->rootViewController() if window != nil else nil
}

file_save :: proc(name: string, data: []u8) -> bool {
	if win.window == nil {
		return os.write_entire_file(headless_output(name), data) == nil
	}
	folder := sdl.GetUserFolder(.DOCUMENTS)
	controller := root_controller()
	if folder == nil || controller == nil {
		return false
	}
	path := strings.concatenate({string(folder), base_name(name)}, context.temp_allocator)
	if os.write_entire_file(path, data) != nil {
		return false
	}
	NS.scoped_autoreleasepool()
	url := NS.URL.fileURLWithPath(ns_string(path))
	items := (^NS.Array)(intrinsics.objc_send(^NS.Object, NS.Array, "arrayWithObject:", url))
	sheet := UI.ActivityViewController.alloc()->initWithActivityItems(items, nil)
	defer sheet->release()
	popover := sheet->popoverPresentationController()
	if popover != nil {
		view := controller->view()
		popover->setSourceView(view)
		popover->setSourceRect(view->bounds())
	}
	controller->presentViewController(sheet, true, nil)
	return true
}

file_open :: proc() {
	controller := root_controller()
	if controller == nil {
		return
	}
	NS.scoped_autoreleasepool()
	if picker_delegate == nil {
		picker_delegate = picker_delegate_make()
	}
	types := (^NS.Array)(intrinsics.objc_send(^NS.Object, NS.Array, "arrayWithObject:", UTTypeItem))
	picker := UI.DocumentPickerViewController.alloc()->initForOpeningContentTypes_asCopy(types, true)
	defer picker->release()
	picker->setDelegate(picker_delegate)
	controller->presentViewController(picker, true, nil)
}

picker_delegate_make :: proc() -> ^UI.DocumentPickerDelegate {
	class := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSObject"), "ZCADDocumentPickerDelegate", 0)
	if class == nil {
		return nil
	}
	ObjC.class_addMethod(
		class,
		intrinsics.objc_find_selector("documentPicker:didPickDocumentsAtURLs:"),
		auto_cast picker_chose,
		"v@:@@",
	)
	ObjC.objc_registerClassPair(class)
	return (^UI.DocumentPickerDelegate)(ObjC.class_createInstance(class, 0))
}

picker_chose :: proc "c" (self: ObjC.id, cmd: ObjC.SEL, picker: ^UI.DocumentPickerViewController, urls: ^NS.Array) {
	context = runtime.default_context()
	NS.scoped_autoreleasepool()
	if urls->count() == 0 {
		return
	}
	url := (^NS.URL)(urls->objectAtIndex(0))
	inbox_put(odin_string(url->path()))
}
