"use strict";

(() => {
	const canvas = document.getElementById("canvas");
	const typing = document.getElementById("typing");
	const safe = document.getElementById("safe");
	const memory = new window.odin.WasmMemoryInterface();
	const encoder = new TextEncoder();
	let wasm = null;
	let scheduled = false;
	let idle = 0;
	let stopped = false;

	const say = (text) => {
		const box = document.getElementById("message");
		box.firstElementChild.textContent = text;
		box.hidden = false;
	};

	const stop = (error) => {
		stopped = true;
		console.error(error);
		say("ZCAD stopped because of an error. Reload the page to continue.");
	};

	const call = (name, ...values) => {
		if (!wasm || stopped) {
			return undefined;
		}
		try {
			return wasm[name](...values);
		} catch (error) {
			stop(error);
			return undefined;
		}
	};

	const send = (data) => {
		const bytes = typeof data === "string" ? encoder.encode(data) : data;
		const pointer = call("zcad_alloc", bytes.length);
		if (pointer) {
			new Uint8Array(memory.memory.buffer, pointer, bytes.length).set(bytes);
		}
		return [pointer, bytes.length];
	};

	const copyOut = (pointer, length) => new Uint8Array(memory.memory.buffer, pointer, length).slice();

	const wake = () => {
		if (!scheduled && wasm && !stopped) {
			scheduled = true;
			requestAnimationFrame(frame);
		}
	};

	const frame = () => {
		scheduled = false;
		clearTimeout(idle);
		measure();
		if (call("zcad_frame")) {
			wake();
		} else if (!stopped) {
			idle = setTimeout(check, 250);
		}
	};

	const check = () => {
		if (call("zcad_wants")) {
			wake();
		} else if (!stopped) {
			idle = setTimeout(check, 250);
		}
	};

	let measured = "";
	const measure = () => {
		const scale = window.devicePixelRatio || 1;
		const width = Math.max(1, Math.round(canvas.clientWidth * scale));
		const height = Math.max(1, Math.round(canvas.clientHeight * scale));
		const style = getComputedStyle(safe);
		const view = window.visualViewport;
		const keyboard = view && view.scale === 1 ? Math.max(0, canvas.clientHeight - view.height - view.offsetTop) : 0;
		const insets = [
			parseFloat(style.paddingLeft),
			parseFloat(style.paddingTop),
			parseFloat(style.paddingRight),
			Math.max(parseFloat(style.paddingBottom), keyboard),
		];
		const next = [width, height, scale, ...insets].join();
		if (next === measured) {
			return;
		}
		measured = next;
		canvas.width = width;
		canvas.height = height;
		call("zcad_resize", width, height, scale, ...insets);
	};

	const framed = window.self !== window.top;
	const REFUSED_STORE = 0;
	const REFUSED_FILE = 1;
	const REFUSED_KEYS = 2;
	const REFUSED_SPEECH = 3;
	const REFUSED_COPY = 4;
	const REFUSED_ONLINE = 5;
	const SERVICES = ["api.typesafe.ai", "api.anthropic.com", "api.openai.com"];
	const PROBE = "https://zcad.invalid/";
	let onlineRefused = false;
	let keysRefused = false;
	let copyRefused = false;

	const downloadsBlocked = () => {
		try {
			const holder = window.frameElement;
			return Boolean(holder) && holder.hasAttribute("sandbox") && !holder.sandbox.contains("allow-downloads");
		} catch {
			return false;
		}
	};

	const refused = (what) => {
		switch (what) {
		case REFUSED_STORE:
			return !database || unsaved.size > 0;
		case REFUSED_FILE:
			return framed;
		case REFUSED_KEYS:
			return keysRefused;
		case REFUSED_SPEECH:
			return !Recognition;
		case REFUSED_ONLINE:
			return onlineRefused;
		case REFUSED_COPY: {
			const was = copyRefused;
			copyRefused = false;
			return was;
		}
		}
		return false;
	};

	const allows = (policy, host) => {
		const rules = policy.split(";").map((rule) => rule.trim().split(/\s+/));
		const [, ...sources] = rules.find(([name]) => name === "connect-src") || rules.find(([name]) => name === "default-src") || [];
		return sources.some((source) => {
			const name = source.replace(/^https:\/\//, "").replace(/[:/].*$/, "");
			return source === "*" || source === "https:" || name === host || (name.startsWith("*.") && host.endsWith(name.slice(1)));
		});
	};

	const onRefusedRequest = (event) => {
		if (event.disposition !== "enforce" || !event.effectiveDirective.startsWith("connect-src")) {
			return;
		}
		const address = event.blockedURI;
		const service = SERVICES.some((host) => address.includes(host));
		const probe = address.startsWith(PROBE.slice(0, -1)) && !SERVICES.some((host) => allows(event.originalPolicy, host));
		if (service || probe) {
			onlineRefused = true;
			wake();
		}
	};

	const probeOnline = () => {
		document.addEventListener("securitypolicyviolation", onRefusedRequest);
		if (framed) {
			fetch(PROBE, { mode: "no-cors", credentials: "omit", referrerPolicy: "no-referrer" }).catch(() => {});
		}
	};

	const copyByHand = (text) => {
		const active = document.activeElement;
		const box = document.createElement("textarea");
		box.value = text;
		box.style.cssText = "position:fixed;opacity:0;pointer-events:none";
		document.body.append(box);
		box.select();
		let copied = false;
		try {
			copied = document.execCommand("copy");
		} catch {
			copied = false;
		}
		box.remove();
		active?.focus?.({ preventScroll: true });
		return copied;
	};

	const copy = async (text) => {
		try {
			await navigator.clipboard.writeText(text);
		} catch {
			if (!copyByHand(text)) {
				copyRefused = true;
				wake();
			}
		}
	};

	let recognition = null;
	let meter = null;
	const Recognition = window.SpeechRecognition || window.webkitSpeechRecognition;
	const SPEECH_IDLE = 1;
	const SPEECH_LISTENING = 2;
	const SPEECH_FAILED = 3;

	const speechReport = (state, text) => {
		call("zcad_speech", state, ...send(text));
		wake();
	};

	const microphoneBlocked = () => framed
		? "This page does not let ZCAD use the microphone. Allow it, or open ZCAD in its own tab to dictate."
		: "The microphone is blocked. Allow it for this page in the browser's site settings.";

	const microphoneState = async () => {
		try {
			return (await navigator.permissions.query({ name: "microphone" })).state;
		} catch {
			return "unknown";
		}
	};

	const microphoneOffered = () => {
		const policy = document.permissionsPolicy || document.featurePolicy;
		return !policy?.allowsFeature || policy.allowsFeature("microphone");
	};

	const meterStart = async (owner, refuse) => {
		try {
			const stream = await navigator.mediaDevices.getUserMedia({ audio: true });
			if (recognition !== owner) {
				stream.getTracks().forEach((track) => track.stop());
				return;
			}
			const audio = new AudioContext();
			const analyser = audio.createAnalyser();
			analyser.fftSize = 1024;
			audio.createMediaStreamSource(stream).connect(analyser);
			const samples = new Float32Array(analyser.fftSize);
			const timer = setInterval(() => {
				analyser.getFloatTimeDomainData(samples);
				const power = samples.reduce((sum, value) => sum + value * value, 0) / samples.length;
				const level = power > 0 ? Math.min(1, Math.max(0, (10 * Math.log10(power) + 60) / 50)) : 0;
				call("zcad_speech_level", level);
				wake();
			}, 33);
			meter = () => {
				clearInterval(timer);
				stream.getTracks().forEach((track) => track.stop());
				audio.close();
			};
		} catch (error) {
			meter = null;
			if (error.name === "NotAllowedError") {
				refuse(microphoneBlocked());
			} else if (error.name === "NotFoundError") {
				refuse("No microphone was found.");
			}
		}
	};

	const speechStart = () => {
		if (!microphoneOffered()) {
			speechReport(SPEECH_FAILED, microphoneBlocked());
			return;
		}
		const session = new Recognition();
		let words = "";
		let failure = "";
		let started = false;
		let over = false;
		const refuse = (reason) => {
			if (!over) {
				failure = failure || reason;
				session.abort();
				setTimeout(session.onend, 1000);
			}
		};
		session.lang = navigator.language;
		session.continuous = true;
		session.interimResults = true;
		session.onstart = () => {
			started = true;
			meterStart(session, refuse);
		};
		setTimeout(async () => {
			if (!started && !over && (await microphoneState()) !== "prompt") {
				refuse("Dictation did not start. The browser may be blocking it.");
			}
		}, 8000);
		microphoneState().then((state) => {
			if (state === "denied") {
				refuse(microphoneBlocked());
			}
		});
		session.onresult = (event) => {
			words = Array.from(event.results, (result) => result[0].transcript).join("").trim();
			speechReport(SPEECH_LISTENING, words);
		};
		session.onerror = (event) => {
			if (event.error === "not-allowed" || event.error === "service-not-allowed") {
				failure = microphoneBlocked();
			} else if (event.error === "audio-capture") {
				failure = "No microphone was found.";
			} else if (event.error === "network") {
				failure = "The browser could not reach its dictation service.";
			} else if (event.error !== "aborted" && event.error !== "no-speech") {
				failure = "Dictation stopped: " + event.error + ".";
			}
		};
		session.onend = () => {
			if (over) {
				return;
			}
			over = true;
			recognition = null;
			if (meter) {
				meter();
				meter = null;
			}
			speechReport(failure ? SPEECH_FAILED : SPEECH_IDLE, failure || words);
		};
		recognition = session;
		try {
			session.start();
		} catch (error) {
			failure = String(error);
			session.onend();
		}
	};

	const request = async (id, method, url, headers, body) => {
		let status = 0;
		let bytes = new Uint8Array(0);
		let failure = "";
		try {
			const response = await fetch(url, {
				method,
				headers,
				body: body.length ? body : undefined,
				credentials: "omit",
				referrerPolicy: "no-referrer",
			});
			status = response.status;
			bytes = new Uint8Array(await response.arrayBuffer());
		} catch (error) {
			await new Promise((resolve) => setTimeout(resolve, 0));
			failure = onlineRefused ? "This page does not allow online services." : String(error.message || error);
		}
		call("zcad_http_done", id, status, ...send(bytes), ...send(failure));
		wake();
	};

	const drop = async (file) => {
		if (file) {
			const bytes = new Uint8Array(await file.arrayBuffer());
			call("zcad_drop", ...send(file.name), ...send(bytes));
			wake();
		}
	};

	const files = new Map();
	const seen = new Map();
	const fresh = new Map();
	const clashes = new Set();
	let database = null;

	const finished = (task) => new Promise((resolve, reject) => {
		task.onsuccess = () => resolve(task.result);
		task.onerror = () => reject(task.error);
	});

	const storeOpen = async () => {
		try {
			const opening = indexedDB.open("zcad", 1);
			opening.onupgradeneeded = () => opening.result.createObjectStore("files");
			const opened = await finished(opening);
			const entries = opened.transaction("files").objectStore("files");
			const [names, values] = await Promise.all([finished(entries.getAllKeys()), finished(entries.getAll())]);
			names.forEach((name, i) => {
				files.set(name, values[i]);
				seen.set(name, values[i]);
			});
			opened.onclose = () => {
				database = null;
			};
			opened.onversionchange = () => {
				database = null;
				opened.close();
			};
			database = opened;
		} catch (error) {
			console.warn("Saved work is not available", error);
		}
	};

	const unsaved = new Set();

	const storeSettle = (name, error) => {
		const known = unsaved.has(name);
		if (error) {
			unsaved.add(name);
			console.warn(`${name} could not be saved`, error);
		} else {
			unsaved.delete(name);
		}
		if (known !== unsaved.has(name)) {
			wake();
		}
	};

	const same = (a, b) => {
		if (!a || !b || a.length !== b.length) {
			return !a && !b;
		}
		const words = a.length >> 2;
		const left = new Uint32Array(a.buffer, a.byteOffset, words);
		const right = new Uint32Array(b.buffer, b.byteOffset, words);
		for (let i = 0; i < words; i += 1) {
			if (left[i] !== right[i]) {
				return false;
			}
		}
		for (let i = words << 2; i < a.length; i += 1) {
			if (a[i] !== b[i]) {
				return false;
			}
		}
		return true;
	};

	const remember = (into, name, bytes) => {
		if (bytes && bytes.length) {
			into.set(name, bytes);
		} else {
			into.delete(name);
		}
	};

	const storeRefresh = (entries, clashing) => {
		const keys = entries.getAllKeys();
		const values = entries.getAll();
		values.onsuccess = () => {
			fresh.set(clashing, undefined);
			keys.result.forEach((name, i) => {
				if (!same(values.result[i], seen.get(name))) {
					fresh.set(name, values.result[i]);
				}
			});
			clashes.add(clashing);
			unsaved.add(clashing);
		};
	};

	const storeRead = (name) => {
		if (fresh.has(name)) {
			remember(files, name, fresh.get(name));
			remember(seen, name, fresh.get(name));
			fresh.delete(name);
		}
		clashes.delete(name);
		return files.get(name);
	};

	const storeSet = (name, bytes) => {
		if (!database) {
			unsaved.add(name);
			return false;
		}
		try {
			const change = database.transaction("files", "readwrite");
			const entries = change.objectStore("files");
			const reading = entries.get(name);
			let before = null;
			let clash = false;
			change.oncomplete = () => {
				if (clash) {
					wake();
					return;
				}
				storeSettle(name, null);
			};
			change.onabort = () => {
				if (before) {
					remember(seen, name, before.bytes);
				}
				storeSettle(name, change.error || new Error("The write was stopped"));
			};
			reading.onsuccess = () => {
				if (!same(reading.result, seen.get(name))) {
					clash = true;
					storeRefresh(entries, name);
					return;
				}
				before = { bytes: reading.result };
				remember(seen, name, bytes);
				if (bytes.length) {
					entries.put(bytes, name);
				} else {
					entries.delete(name);
				}
				change.commit?.();
			};
			remember(files, name, bytes);
		} catch (error) {
			console.warn(`${name} could not be saved`, error);
			unsaved.add(name);
		}
		return !unsaved.has(name);
	};

	const stored = "zcad.secret.";
	const page = {
		page_now: () => performance.now() / 1000,
		page_wake: wake,
		page_fail: (pointer, length) => {
			stopped = true;
			say("ZCAD could not use the graphics device. " + memory.loadString(pointer, length));
		},
		page_http: (id, method, methodLength, url, urlLength, headers, headersLength, body, bodyLength) => {
			const parts = memory.loadString(headers, headersLength).split("\n");
			const pairs = [];
			for (let i = 0; i + 1 < parts.length; i += 2) {
				pairs.push([parts[i], parts[i + 1]]);
			}
			request(id, memory.loadString(method, methodLength), memory.loadString(url, urlLength), pairs, copyOut(body, bodyLength));
		},
		page_secret_load: (name, length, out) => {
			let value = "";
			try {
				value = localStorage.getItem(stored + memory.loadString(name, length)) || "";
			} catch {
				value = "";
			}
			const [pointer, size] = send(value);
			memory.storeU32(out, pointer);
			memory.storeU32(out + 4, size);
		},
		page_secret_store: (name, nameLength, value, valueLength) => {
			const key = stored + memory.loadString(name, nameLength);
			try {
				if (valueLength) {
					localStorage.setItem(key, memory.loadString(value, valueLength));
				} else {
					localStorage.removeItem(key);
				}
				keysRefused = false;
			} catch (error) {
				console.warn("Storage is not available", error);
				keysRefused = true;
			}
			return !keysRefused;
		},
		page_store_get: (name, length, out) => {
			const bytes = storeRead(memory.loadString(name, length));
			const [pointer, size] = bytes ? send(bytes) : [0, 0];
			memory.storeU32(out, pointer);
			memory.storeU32(out + 4, size);
		},
		page_store_set: (name, nameLength, data, length) => storeSet(memory.loadString(name, nameLength), copyOut(data, length)),
		page_store_failed: (name, length) => unsaved.has(memory.loadString(name, length)),
		page_store_clash: (name, length) => clashes.has(memory.loadString(name, length)),
		page_refused: refused,
		page_framed: () => framed,
		page_save: (name, nameLength, data, length) => {
			if (downloadsBlocked()) {
				return false;
			}
			const link = document.createElement("a");
			link.download = memory.loadString(name, nameLength);
			link.href = URL.createObjectURL(new Blob([copyOut(data, length)]));
			link.click();
			setTimeout(() => URL.revokeObjectURL(link.href), 60000);
			return true;
		},
		page_open: () => {
			const input = document.createElement("input");
			input.type = "file";
			input.onchange = () => drop(input.files[0]);
			input.click();
		},
		page_copy: (text, length) => {
			copy(memory.loadString(text, length));
		},
		page_text_input: (on, x, y, width, height) => {
			if (on) {
				typing.style.transform = `translate(${x}px, ${y}px)`;
				if (document.activeElement !== typing) {
					typing.focus({ preventScroll: true });
				}
			} else if (document.activeElement === typing) {
				typing.blur();
			}
		},
		page_speech_supported: () => Boolean(Recognition),
		page_speech_start: speechStart,
		page_speech_stop: () => recognition?.stop(),
	};

	const touchDown = 0;
	const touchMove = 1;
	const touchUp = 2;
	const touchCancel = 3;

	const listen = (target, names, handler) => {
		for (const name of names.split(" ")) {
			target.addEventListener(name, handler, { passive: false });
		}
	};

	const touches = { pointerdown: touchDown, pointermove: touchMove, pointerup: touchUp, pointercancel: touchCancel };
	const onPointer = (event) => {
		event.preventDefault();
		if (event.type === "pointerdown") {
			if (!document.hasFocus()) {
				window.focus();
			}
			canvas.setPointerCapture(event.pointerId);
		}
		if (event.pointerType === "touch") {
			call("zcad_touch", event.pointerId, event.clientX, event.clientY, touches[event.type]);
		} else {
			call("zcad_mouse", event.clientX, event.clientY, event.type === "pointercancel" ? 0 : event.buttons);
		}
		if (event.type === "pointerup" && event.pointerType === "touch") {
			measure();
			call("zcad_frame");
		}
		wake();
	};

	let pasteKey = null;
	const onKey = (event) => {
		const composing = event.isComposing || event.keyCode === 229;
		if (composing) {
			return;
		}
		const command = event.ctrlKey || event.metaKey;
		const name = event.key === " " ? "Space" : event.key;
		const deliver = () => {
			call("zcad_key", ...send(name), event.type === "keydown", event.shiftKey, event.ctrlKey, event.altKey, event.metaKey);
			wake();
		};
		if (event.type === "keydown" && command && name.toLowerCase() === "v") {
			pasteKey = deliver;
			return;
		}
		deliver();
		const printable = name.length === 1 || name === "Space";
		if (event.type === "keydown" && printable && !command && !event.altKey && document.activeElement !== typing) {
			event.preventDefault();
			type(event.key);
			return;
		}
		if (event.type === "keydown" && ((command && "sofgkpzy".includes(name.toLowerCase())) || (!printable && !/^F\d+$/.test(name)))) {
			event.preventDefault();
		}
	};

	const type = (text) => {
		if (text) {
			call("zcad_text", ...send(text));
			wake();
		}
	};

	const press = (name) => {
		for (const down of [true, false]) {
			call("zcad_key", ...send(name), down, false, false, false, false);
		}
		wake();
	};

	const onEdit = (event) => {
		if (event.isComposing || event.inputType === "insertCompositionText") {
			return;
		}
		event.preventDefault();
		if (event.inputType === "insertLineBreak" || event.inputType === "insertParagraph") {
			press("Enter");
		} else if (event.inputType === "deleteContentBackward") {
			press("Backspace");
		} else if (event.inputType.startsWith("insert") && event.inputType !== "insertFromPaste") {
			type(event.data);
		}
	};

	const resetTyping = () => {
		typing.value = "  ";
		typing.setSelectionRange(2, 2);
	};

	const bind = () => {
		listen(canvas, "pointerdown pointermove pointerup pointercancel", onPointer);
		listen(canvas, "mousedown contextmenu selectstart", (event) => event.preventDefault());
		listen(canvas, "pointerleave", (event) => {
			if (event.pointerType !== "touch") {
				call("zcad_mouse_leave");
				wake();
			}
		});
		listen(canvas, "wheel", (event) => {
			event.preventDefault();
			call("zcad_wheel", event.deltaX, event.deltaY, event.deltaMode, event.ctrlKey);
			wake();
		});
		let magnified = 1;
		listen(window, "gesturestart gesturechange", (event) => {
			event.preventDefault();
			if (event.type === "gesturechange") {
				call("zcad_pinch", event.scale / magnified);
				wake();
			}
			magnified = event.scale;
		});
		listen(window, "keydown keyup", onKey);
		listen(window, "paste", (event) => {
			event.preventDefault();
			call("zcad_clipboard", ...send(event.clipboardData.getData("text/plain")));
			if (pasteKey) {
				pasteKey();
				pasteKey = null;
			}
			wake();
		});
		listen(typing, "beforeinput", onEdit);
		listen(typing, "compositionend", (event) => {
			type(event.data);
			resetTyping();
		});
		listen(typing, "focus", resetTyping);
		listen(window, "blur", () => {
			call("zcad_blur");
			wake();
		});
		listen(window, "dragover", (event) => event.preventDefault());
		listen(window, "drop", (event) => {
			event.preventDefault();
			for (const file of event.dataTransfer.files) {
				drop(file);
			}
		});
		listen(window, "resize", wake);
		if (window.visualViewport) {
			listen(window.visualViewport, "resize scroll", wake);
		}
		new ResizeObserver(wake).observe(canvas);
	};

	const compile = async (imports) => {
		const response = await fetch("zcad.wasm");
		if (!response.ok) {
			throw new Error(`zcad.wasm returned ${response.status}`);
		}
		if ((response.headers.get("Content-Type") || "").startsWith("application/wasm")) {
			return WebAssembly.instantiateStreaming(response, imports);
		}
		return WebAssembly.instantiate(await response.arrayBuffer(), imports);
	};

	const start = async () => {
		if (!navigator.gpu) {
			say("ZCAD needs WebGPU. Open this page in a current version of Chrome, Edge, Safari or Firefox.");
			return;
		}
		probeOnline();
		memory.setIntSize(4);
		const gpu = new window.odin.WebGPUInterface(memory);
		const imports = {
			...window.odin.setupDefaultImports(memory),
			wgpu: gpu.getInterface(),
			zcad: page,
		};
		const [adapter, module] = await Promise.all([navigator.gpu.requestAdapter(), compile(imports), storeOpen()]);
		if (!adapter) {
			say("ZCAD needs WebGPU, and this browser found no graphics device it can use. Turn on hardware acceleration, or try another browser.");
			return;
		}
		wasm = module.instance.exports;
		memory.setExports(wasm);
		memory.setMemory(wasm.memory);
		window.zcad = wasm;
		measure();
		call("_start");
		bind();
	};

	start().catch(stop);
})();
