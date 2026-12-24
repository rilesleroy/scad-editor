package main

import "../stub"
import "z:platform"

main :: proc() {
	platform.run(stub.callbacks())
}
