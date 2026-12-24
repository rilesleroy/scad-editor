"use strict";

const path = require("node:path");
const { chromium, expect, flags, out, serve } = require("./browser.js");

const SIZE = 30_000_000;
const SMALL_QUOTA = 1_000_000;

const ready = (page) => page.waitForFunction(() => window.zcad && window.zcad.zcad_frames_drawn() > 0, undefined, { timeout: 60000 });
const failed = (page) => page.evaluate(() => Boolean(window.zcad.test_failed()));
const matches = (page, size, seed) => page.evaluate(([n, s]) => Boolean(window.zcad.test_matches(n, s)), [size, seed]);

const write = (page, size, seed) => page.evaluate(async ([n, s]) => {
	const begin = performance.now();
	const accepted = Boolean(window.zcad.test_write(n, s));
	return { accepted, ms: Math.round(performance.now() - begin) };
}, [size, seed]);

const storedMatches = (page, size, seed) => page.evaluate(([n, s]) => new Promise((resolve, reject) => {
	const opening = indexedDB.open("zcad", 1);
	opening.onerror = () => reject(opening.error);
	opening.onsuccess = () => {
		const reading = opening.result.transaction("files").objectStore("files").get("current.zcad");
		reading.onerror = () => reject(reading.error);
		reading.onsuccess = () => {
			opening.result.close();
			const bytes = reading.result || new Uint8Array(0);
			resolve(bytes.length === n && bytes.every((byte, i) => {
				const x = Math.imul(i + s, 2654435761) >>> 0;
				return byte === (((x ^ (x >>> 15)) >>> 7) & 255);
			}));
		};
	};
}), [size, seed]);

const watch = async (page) => {
	const problems = [];
	page.on("console", (message) => {
		if (message.type() === "error" || message.type() === "warning") {
			problems.push(message.text());
		}
	});
	page.on("pageerror", (error) => problems.push(String(error)));
	return problems;
};

const largeProject = async (browser, origin) => {
	const page = await browser.newPage();
	const problems = await watch(page);
	await page.goto(origin);
	await ready(page);
	const { accepted, ms } = await write(page, SIZE, 1);
	expect(accepted, "a 30 MB save is accepted");
	const begin = Date.now();
	expect(await storedMatches(page, SIZE, 1), "the browser database holds the same 30 MB");
	console.log(`the save held the page for ${ms} ms, and reading it back from the database took ${Date.now() - begin} ms`);
	expect(!(await failed(page)), "a finished save is not reported as failed");
	const reload = Date.now();
	await page.reload();
	await ready(page);
	console.log(`reloading to the first frame with 30 MB saved took ${Date.now() - reload} ms`);
	const read = await page.evaluate((n) => {
		const start = performance.now();
		return { same: Boolean(window.zcad.test_matches(n, 1)), ms: Math.round(performance.now() - start) };
	}, SIZE);
	expect(read.same, `all 30 MB match after a reload (${read.ms} ms to load and compare)`);
	expect(problems.length === 0, "the console has no errors " + problems.join("\n"));
	await page.close();
};

const twoTabs = async (browser, origin) => {
	const context = await browser.newContext();
	const [first, second] = [await context.newPage(), await context.newPage()];
	for (const page of [first, second]) {
		await page.goto(origin);
		await ready(page);
	}
	const clash = (page) => page.evaluate(() => Boolean(window.zcad.test_clash()));
	const until = (page, name) => page.waitForFunction((n) => Boolean(window.zcad[n]()), name, { timeout: 10000 });
	await write(first, 1000, 1);
	expect(await storedMatches(first, 1000, 1), "the first tab saves");
	await write(second, 2000, 2);
	await until(second, "test_clash");
	expect(await storedMatches(second, 1000, 1), "the second tab does not overwrite the first");
	expect(!(await clash(first)), "the first tab has no clash");
	await write(first, 1500, 3);
	expect(await storedMatches(first, 1500, 3), "the first tab goes on saving");
	await write(second, 2000, 4);
	await second.waitForFunction(() => Boolean(window.zcad.test_matches(1500, 3)), undefined, { timeout: 10000 });
	expect(await matches(second, 1500, 3), "the second tab reads what the first saved last");
	expect(!(await clash(second)), "reading settles the clash");
	await write(second, 2000, 5);
	expect(await storedMatches(second, 2000, 5), "after reading, the second tab may save");
	await context.close();
};

const failedWrite = async (browser, origin) => {
	const context = await browser.newContext();
	const page = await context.newPage();
	const problems = await watch(page);
	await page.goto(origin);
	await ready(page);
	const session = await context.newCDPSession(page);
	await session.send("Storage.overrideQuotaForOrigin", { origin, quotaSize: SMALL_QUOTA });
	await write(page, 1000, 2);
	expect(await storedMatches(page, 1000, 2), "a small save works before the disk is full");
	const frames = await page.evaluate(() => window.zcad.zcad_frames_drawn());
	const first = await write(page, 5 * SMALL_QUOTA, 3);
	expect(first.accepted, "the save is accepted before the browser refuses it");
	await page.waitForFunction(() => window.zcad.test_failed(), undefined, { timeout: 20000 });
	await page.waitForFunction((n) => window.zcad.test_frame_saw_failure() && window.zcad.zcad_frames_drawn() > n, frames, { timeout: 5000 });
	expect(true, "a refused save reaches the program in a new frame without any input");
	expect(problems.some((text) => text.includes("could not be saved")), "the console says why: " + problems[0]);
	expect(!(await write(page, 5 * SMALL_QUOTA, 3)).accepted, "saving again returns false while the last save has failed");
	expect(await storedMatches(page, 1000, 2), "the earlier save is still in the database");
	await session.send("Storage.overrideQuotaForOrigin", { origin });
	await write(page, 2000, 4);
	await page.waitForFunction(() => !window.zcad.test_failed() && !window.zcad.test_frame_saw_failure(), undefined, { timeout: 5000 });
	expect((await write(page, 2000, 4)).accepted, "saving works again once there is room");
	await page.reload();
	await ready(page);
	expect(await matches(page, 2000, 4), "the later save is there after a reload");
	await context.close();
};

const readDuringClash = async (browser, origin) => {
	const context = await browser.newContext();
	const [first, second] = [await context.newPage(), await context.newPage()];
	for (const page of [first, second]) {
		await page.goto(origin);
		await ready(page);
	}
	await write(first, 1000, 1);
	expect(await storedMatches(first, 1000, 1), "the first tab saves before the clash");
	const result = await second.evaluate(() => new Promise((resolve) => {
		const getAll = IDBObjectStore.prototype.getAll;
		IDBObjectStore.prototype.getAll = function (...args) {
			const request = getAll.apply(this, args);
			let read = false;
			this.transaction.addEventListener("complete", () => setTimeout(() => resolve({ read, clash: Boolean(window.zcad.test_clash()) }), 0));
			queueMicrotask(() => request.addEventListener("success", () => {
				read = Boolean(window.zcad.test_matches(1000, 1));
			}));
			return request;
		};
		window.zcad.test_write(2000, 2);
	}));
	expect(result.read, "a read while a clash is recorded gets the other tab's work");
	expect(!result.clash, "a read while a clash is recorded settles it");
	await context.close();
};

const noDatabase = async (browser, origin) => {
	const context = await browser.newContext();
	const page = await context.newPage();
	await page.addInitScript(() => {
		IDBFactory.prototype.open = () => {
			throw new Error("blocked by the test");
		};
	});
	await page.goto(origin);
	await ready(page);
	expect(!(await write(page, 10, 5)).accepted && (await failed(page)), "a browser without storage reports every save as failed");
	await context.close();
};

const main = async () => {
	const server = await serve(path.join(out, "web-store"));
	const origin = `http://127.0.0.1:${server.address().port}`;
	const browser = await chromium.launch({ args: flags });
	try {
		await largeProject(browser, origin);
		await failedWrite(browser, origin);
		await twoTabs(browser, origin);
		await readDuringClash(browser, origin);
		await noDatabase(browser, origin);
	} finally {
		await browser.close();
		server.close();
	}
};

main().catch((error) => {
	console.error(error);
	process.exit(1);
});
