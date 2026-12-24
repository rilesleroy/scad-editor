"use strict";

const fs = require("node:fs");
const http = require("node:http");
const path = require("node:path");
const { chromium, expect, flags, out, root } = require("./browser.js");

const types = { ".html": "text/html", ".js": "text/javascript", ".wasm": "application/wasm" };
const sandboxes = {
	closed: "allow-scripts",
	kept: "allow-scripts allow-same-origin",
};

const serve = () => new Promise((resolve) => {
	const dist = path.join(root, "dist");
	const server = http.createServer((request, response) => {
		const name = new URL(request.url, "http://localhost").pathname;
		const headers = { "Access-Control-Allow-Origin": "*" };
		if (name.startsWith("/strict/")) {
			headers["Content-Security-Policy"] = "connect-src 'self' blob: data:";
		}
		if (name === "/strict/holder") {
			response.writeHead(200, { "Content-Type": "text/html" });
			response.end('<!DOCTYPE html><style>html,body,iframe{margin:0;width:100%;height:100%;border:0;display:block}</style><iframe src="/strict/index.html"></iframe>');
			return;
		}
		if (name.startsWith("/holder/")) {
			const sandbox = sandboxes[name.slice(8)];
			response.writeHead(200, { "Content-Type": "text/html" });
			response.end(`<!DOCTYPE html><style>html,body,iframe{margin:0;width:100%;height:100%;border:0;display:block;background:#333}</style><iframe sandbox="${sandbox}" src="/index.html"></iframe>`);
			return;
		}
		const file = path.join(dist, path.basename(name));
		if (!fs.existsSync(file)) {
			response.writeHead(404).end();
			return;
		}
		response.writeHead(200, { ...headers, "Content-Type": types[path.extname(file)] || "application/octet-stream" });
		fs.createReadStream(file).pipe(response);
	});
	server.listen(0, "127.0.0.1", () => resolve(server));
});

const inside = async (browser, origin, name) => {
	const page = await browser.newPage({ viewport: { width: 1280, height: 800 } });
	const errors = [];
	let downloads = 0;
	page.on("pageerror", (error) => errors.push(String(error)));
	page.on("download", () => {
		downloads += 1;
	});
	await page.goto(`${origin}/holder/${name}`);
	const frame = page.frames()[1];
	await frame.waitForFunction(() => window.zcad && window.zcad.zcad_frames_drawn() > 0, undefined, { timeout: 60000 });
	await page.waitForTimeout(3000);
	const picture = (step) => page.screenshot({ path: path.join(out, `frame-${name}-${step}.png`) });
	const start = await picture("start");
	await page.mouse.click(640, 764);
	await page.keyboard.type("add a 60x40x5 plate and drill a 6mm hole through it", { delay: 5 });
	await page.keyboard.press("Enter");
	await page.waitForTimeout(3500);
	const worked = await picture("work");
	expect(!start.equals(worked), `${name}: the app takes typing inside a frame`);
	await page.waitForTimeout(12000);
	await page.keyboard.press("Control+s");
	await page.waitForTimeout(1500);
	await picture("save");
	expect(downloads === 0, `${name}: the frame blocks the download`);
	await page.waitForTimeout(8000);
	await page.mouse.click(913, 764);
	await page.waitForTimeout(2000);
	await picture("dictate");
	expect(await frame.locator("#message").isHidden(), `${name}: the app does not stop`);
	expect(errors.length === 0, `${name}: no errors ${errors.join("\n")}`);
	await page.close();
};

const withoutServices = async (browser, origin, name, address) => {
	const context = await browser.newContext({ viewport: { width: 1280, height: 800 } });
	await context.addInitScript(() => {
		window.localStorage.setItem("zcad.secret.openai", "not-a-key");
		window.localStorage.setItem("zcad.secret.openai_model", "not-a-model");
	});
	const page = await context.newPage();
	const answered = [];
	page.on("response", (response) => {
		if (!response.url().startsWith(origin) && !/^(blob|data):/.test(response.url())) {
			answered.push(response.url());
		}
	});
	await page.goto(origin + address);
	const frame = page.frames().at(-1);
	await frame.waitForFunction(() => window.zcad && window.zcad.zcad_frames_drawn() > 0, undefined, { timeout: 60000 });
	await page.waitForTimeout(1500);
	const picture = (step) => page.screenshot({ path: path.join(out, `strict-${name}-${step}.png`) });
	await picture("start");
	await page.mouse.click(640, 764);
	await page.keyboard.type("design a walking robot with four legs", { delay: 5 });
	await page.keyboard.press("Enter");
	await page.waitForTimeout(6000);
	await picture("asked");
	await page.mouse.click(1246, 34);
	await page.waitForTimeout(2000);
	await picture("settings");
	expect(answered.length === 0, `${name}: nothing outside the page answers ${answered.join(" ")}`);
	expect(await frame.locator("#message").isHidden(), `${name}: the app does not stop`);
	await context.close();
};

const main = async () => {
	fs.mkdirSync(out, { recursive: true });
	const server = await serve();
	const browser = await chromium.launch({ args: flags });
	try {
		for (const name of Object.keys(sandboxes)) {
			await inside(browser, `http://127.0.0.1:${server.address().port}`, name);
		}
		await withoutServices(browser, `http://127.0.0.1:${server.address().port}`, "framed", "/strict/holder");
		await withoutServices(browser, `http://127.0.0.1:${server.address().port}`, "alone", "/strict/index.html");
	} finally {
		await browser.close();
		server.close();
	}
};

main().catch((error) => {
	console.error(error);
	process.exit(1);
});
