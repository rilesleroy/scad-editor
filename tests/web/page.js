"use strict";

const fs = require("node:fs");
const http = require("node:http");
const path = require("node:path");
const { execFileSync } = require("node:child_process");

const load = () => {
	try {
		return require("playwright");
	} catch {
		const root = execFileSync("npm", ["root", "-g"], { encoding: "utf8" }).trim();
		return require(path.join(root, "playwright"));
	}
};

const { chromium } = load();
const root = path.resolve(__dirname, "../..");
const dist = path.join(root, "dist");
const out = path.join(root, "build");
const types = { ".html": "text/html", ".js": "text/javascript", ".wasm": "application/wasm" };

const expect = (condition, message) => {
	if (!condition) {
		throw new Error(message);
	}
	console.log("ok", message);
};

const serve = () => new Promise((resolve) => {
	const server = http.createServer((request, response) => {
		const name = path.normalize(decodeURIComponent(new URL(request.url, "http://localhost").pathname));
		const file = path.join(dist, name === "/" ? "index.html" : name);
		if (!file.startsWith(dist) || !fs.existsSync(file)) {
			response.writeHead(404).end();
			return;
		}
		response.writeHead(200, { "Content-Type": types[path.extname(file)] || "application/octet-stream" });
		fs.createReadStream(file).pipe(response);
	});
	server.listen(0, "127.0.0.1", () => resolve(server));
});

const picture = async (browser, png) => {
	const page = await browser.newPage();
	const found = await page.evaluate(async (data) => {
		const image = new Image();
		image.src = "data:image/png;base64," + data;
		await image.decode();
		const canvas = document.createElement("canvas");
		canvas.width = image.width;
		canvas.height = image.height;
		const context = canvas.getContext("2d");
		context.drawImage(image, 0, 0);
		const pixels = context.getImageData(0, 0, image.width, image.height).data;
		const colors = new Set();
		let lit = 0;
		for (let i = 0; i < pixels.length; i += 4) {
			colors.add((pixels[i] << 16) | (pixels[i + 1] << 8) | pixels[i + 2]);
			lit += Math.max(pixels[i], pixels[i + 1], pixels[i + 2]) > 24 ? 1 : 0;
		}
		return { colors: colors.size, lit: (lit * 4) / pixels.length };
	}, png.toString("base64"));
	await page.close();
	return found;
};

const expectPicture = async (browser, png, name) => {
	const { colors, lit } = await picture(browser, png);
	const detail = `${colors} colours, ${(lit * 100).toFixed(2)}% lit`;
	expect(colors >= 3 && lit > 0.002 && lit < 0.98, `${name} shows the program (${detail})`);
};

const saved = (page) => page.evaluate(() => new Promise((resolve, reject) => {
	const opening = indexedDB.open("zcad", 1);
	opening.onerror = () => reject(opening.error);
	opening.onsuccess = () => {
		const reading = opening.result.transaction("files").objectStore("files").get("current.zcad");
		reading.onerror = () => reject(reading.error);
		reading.onsuccess = () => {
			opening.result.close();
			resolve(reading.result ? reading.result.length : 0);
		};
	};
}));

const drawn = (page) => page.evaluate(() => window.zcad ? window.zcad.zcad_frames_drawn() : 0);

const withoutWebGpu = async (origin) => {
	const browser = await chromium.launch();
	const page = await browser.newPage();
	await page.addInitScript(() => Object.defineProperty(Navigator.prototype, "gpu", { get: () => undefined }));
	await page.goto(origin);
	await page.waitForSelector("#message:not([hidden])");
	expect((await page.textContent("#message")).includes("needs WebGPU"), "a browser without WebGPU gets a clear message");
	await browser.close();
};

const withWebGpu = async (origin) => {
	const browser = await chromium.launch({
		args: ["--enable-unsafe-webgpu", "--use-webgpu-adapter=swiftshader", "--enable-features=Vulkan", "--use-vulkan=swiftshader", "--use-angle=swiftshader"],
	});
	const page = await browser.newPage({ viewport: { width: 1280, height: 800 } });
	const problems = [];
	const outside = [];
	page.on("console", (message) => {
		if (message.type() === "error" || message.type() === "warning") {
			problems.push(message.text());
		}
	});
	page.on("pageerror", (error) => problems.push(String(error)));
	page.on("request", (request) => {
		if (!request.url().startsWith(origin) && !/^(data|blob):/.test(request.url())) {
			outside.push(request.url());
		}
	});
	const started = Date.now();
	await page.goto(origin);
	await page.waitForFunction(() => window.zcad && window.zcad.zcad_frames_drawn() > 0, undefined, { timeout: 60000 }).catch(async (error) => {
		console.error(problems.join("\n"), await page.textContent("#message"));
		throw error;
	});
	console.log("first frame ms", Date.now() - started);
	const before = await page.screenshot();
	await page.mouse.click(640, 740);
	await page.keyboard.type("make a 60 x 40 mm mounting plate with four holes", { delay: 5 });
	await page.waitForTimeout(500);
	const typed = await page.screenshot({ path: path.join(out, "web-typed.png") });
	await expectPicture(browser, typed, "the typed prompt");
	expect(!before.equals(typed), "typing a prompt changes the picture");
	await page.keyboard.press("Enter");
	await page.waitForTimeout(1500);
	const sent = await page.screenshot({ path: path.join(out, "web.png") });
	await expectPicture(browser, sent, "the sent prompt");
	expect(!typed.equals(sent), "sending the prompt changes the picture");
	await page.mouse.wheel(0, 200);
	const count = await drawn(page);
	await page.setViewportSize({ width: 390, height: 844 });
	await page.waitForFunction((n) => window.zcad.zcad_frames_drawn() > n, count);
	await page.waitForTimeout(500);
	await expectPicture(browser, await page.screenshot({ path: path.join(out, "web-phone.png") }), "a phone sized window");
	const size = await saved(page);
	expect(size > 0, `the work is saved in the browser (${size} bytes)`);
	await page.setViewportSize({ width: 1280, height: 800 });
	await page.reload();
	await page.waitForFunction(() => window.zcad && window.zcad.zcad_frames_drawn() > 0, undefined, { timeout: 60000 });
	await page.waitForTimeout(500);
	const restored = await page.screenshot({ path: path.join(out, "web-restored.png") });
	await expectPicture(browser, restored, "the page after a reload");
	expect(!before.equals(restored), "a reload brings the work back");
	expect(await page.isHidden("#message"), "no error message is shown");
	expect(outside.length === 0, "no request leaves the page " + outside.join(" "));
	expect(problems.length === 0, "the console has no errors " + problems.join("\n"));
	await browser.close();
};

const main = async () => {
	fs.mkdirSync(out, { recursive: true });
	const server = await serve();
	const origin = `http://127.0.0.1:${server.address().port}`;
	try {
		await withoutWebGpu(origin);
		await withWebGpu(origin);
	} finally {
		server.close();
	}
};

main().catch((error) => {
	console.error(error);
	process.exit(1);
});
