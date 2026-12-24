package main

import "z:app"
import "z:platform"

main :: proc() {
	platform.run(app.callbacks())
}
