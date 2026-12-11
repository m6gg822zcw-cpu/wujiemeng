"""Check the deployed web interface with the runner's browser and a real picture."""
import base64
import os
import shutil
import sys
from pathlib import Path

from playwright.sync_api import expect, sync_playwright

image = Path(sys.argv[1])
url = os.getenv("WUJIE_TEST_URL", "http://127.0.0.1:8765")
chrome = shutil.which("google-chrome") or shutil.which("chromium")
if not chrome:
    raise RuntimeError("Chrome is required for the web interface check")

with sync_playwright() as playwright:
    browser = playwright.chromium.launch(executable_path=chrome, headless=True)
    context = browser.new_context(viewport={"width": 390, "height": 844}, permissions=["clipboard-read", "clipboard-write"])
    page = context.new_page()
    page.goto(url)
    assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
    page.locator("#token").fill(os.environ["WUJIE_TOKEN"])
    page.locator("#test").click()
    expect(page.locator("#health")).to_contain_text("就绪")
    page.locator("#file").set_input_files(image)
    page.locator("#run").click()
    first_tag = page.locator("#tags article span").first
    expect(first_tag).to_be_visible()
    tag = first_tag.inner_text()
    page.locator("#tags article").first.get_by_text("+", exact=True).click()
    page.locator("#copy").click()
    expect(page.locator("#msg")).to_have_text("已复制")
    assert page.evaluate("navigator.clipboard.readText()").split(", ")[0] == "{" + tag + "}"
    page.locator("#threshold").fill("0.40")
    page.locator("#run").click()
    expect(page.locator("#msg")).to_contain_text("命中本地缓存")
    encoded = base64.b64encode(image.read_bytes()).decode("ascii")
    for event_type in ("paste", "drop"):
        page.evaluate("""([kind, data]) => {
            const files = new DataTransfer();
            const bytes = Uint8Array.from(atob(data), c => c.charCodeAt(0));
            files.items.add(new File([bytes], "reference.jpg", {type:"image/jpeg"}));
            if (kind === "drop") {
                document.querySelector("#drop").dispatchEvent(new DragEvent("drop", {dataTransfer: files}));
            } else {
                document.dispatchEvent(new ClipboardEvent("paste", {clipboardData: files}));
            }
        }""", [event_type, encoded])
        expect(page.locator("#copy")).to_be_disabled()
        expect(page.locator("#preview")).to_be_visible()
        page.locator("#run").click()
        expect(page.locator("#msg")).to_contain_text("命中本地缓存")
    browser.close()

print("Web checks passed: mobile width, authentication, file, paste, drop, preview, tag weighting, copy and cache.")

