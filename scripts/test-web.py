#!/usr/bin/env python3
# SPDX-License-Identifier: MIT OR Apache-2.0
# /// script
# requires-python = ">=3.10"
# dependencies = ["playwright==1.66.1"]
# ///
"""Run both WebGPU readback tests in installed Chrome after scripts/build web."""
import argparse
from contextlib import closing
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread

from playwright.sync_api import TimeoutError, sync_playwright


class Files(SimpleHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/favicon.ico":
            self.send_response(204)
            self.end_headers()
        else:
            super().do_GET()


def run(browser, url):
    errors = []

    def console(message):
        if message.type == "error":
            errors.append(message.text)

    with closing(browser.new_page()) as page:
        page.on("pageerror", lambda error: errors.append(error.stack or str(error)))
        page.on("console", console)
        # Each host reports only after mapping and checking the GPU buffers.
        try:
            page.goto(url)
            result = page.locator("html[data-result]").get_attribute("data-result", timeout=150_000)
            if result != "pass":
                errors.append(page.locator("output").inner_text())
        except TimeoutError as error:
            errors.append(str(error))
    if errors:
        raise SystemExit(f"{url} failed\n" + "\n".join(errors))
    print(f"{url} passed", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--swiftshader", action="store_true", help="Use Chrome's software WebGPU adapter")
    args = []
    if parser.parse_args().swiftshader:
        args = ["--enable-unsafe-webgpu", "--use-webgpu-adapter=swiftshader"]
    files = partial(Files, directory=Path(__file__).resolve().parents[1])
    with ThreadingHTTPServer(("127.0.0.1", 0), files) as server, sync_playwright() as playwright:
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            with closing(playwright.chromium.launch(channel="chrome", args=args)) as browser:
                for name in ("r3d_web", "velox"):
                    run(browser, f"http://127.0.0.1:{server.server_port}/examples/{name}/")
        finally:
            server.shutdown()


if __name__ == "__main__":
    main()
