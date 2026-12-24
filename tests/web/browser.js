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
const out = path.join(root, "build");
const flags = ["--enable-unsafe-webgpu", "--use-webgpu-adapter=swiftshader", "--enable-features=Vulkan", "--use-vulkan=swiftshader", "--use-angle=swiftshader"];
const types = { ".html": "text/html", ".js": "text/javascript", ".wasm": "application/wasm" };

const expect = (condition, message) => {
	if (!condition) {
		throw new Error(message);
	}
	console.log("ok", message);
};

const serve = (dist) => new Promise((resolve) => {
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

module.exports = { chromium, expect, flags, out, root, serve };
