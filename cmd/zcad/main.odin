package main

import "../stub"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "z:platform"

USAGE :: `usage: zcad [file.zcad | file.z] [options]
  --screenshot out.png   render without a window and save the last frame
  --script file          play prompts and input events without a window
  --size 1440x900        window or image size in pixels
  --scale 2              pixels per point without a window
  --frames 60            frames to draw without a window
  --version              print the version`

main :: proc() {
	options, message := parse_arguments(os.args[1:])
	switch message {
	case "":
	case "version":
		fmt.println("zcad", platform.VERSION)
		return
	case "help":
		fmt.println(USAGE)
		return
	case:
		fmt.eprintln("zcad:", message)
		fmt.eprintln(USAGE)
		os.exit(2)
	}
	platform.run(stub.callbacks(), options)
}

parse_arguments :: proc(arguments: []string) -> (options: platform.Options, message: string) {
	for i := 0; i < len(arguments); i += 1 {
		argument := arguments[i]
		if !strings.has_prefix(argument, "-") {
			if options.open_path != "" {
				return options, "only one file can be opened"
			}
			options.open_path = argument
			continue
		}
		if strings.has_prefix(argument, "-psn_") || strings.has_prefix(argument, "-NS") {
			continue
		}
		switch argument {
		case "--version":
			return options, "version"
		case "--help", "-h":
			return options, "help"
		}
		if i + 1 >= len(arguments) {
			return options, fmt.tprintf("%s needs a value", argument)
		}
		i += 1
		value := arguments[i]
		ok := true
		switch argument {
		case "--screenshot":
			options.screenshot = value
		case "--script":
			options.script = value
		case "--frames":
			options.frames, ok = strconv.parse_int(value)
			ok &&= options.frames > 0
		case "--scale":
			options.scale, ok = strconv.parse_f32(value)
			ok &&= options.scale > 0 && options.scale <= 8
		case "--size":
			width, _, height := strings.partition(value, "x")
			w, w_ok := strconv.parse_int(width)
			h, h_ok := strconv.parse_int(height)
			options.size = {w, h}
			ok = w_ok && h_ok && min(w, h) > 0 && max(w, h) <= 8192
		case:
			return options, fmt.tprintf("unknown option %s", argument)
		}
		if !ok {
			return options, fmt.tprintf("%s is not valid for %s", value, argument)
		}
	}
	return options, ""
}
