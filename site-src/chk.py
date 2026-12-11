import asyncio
from playwright.async_api import async_playwright
async def main():
    async with async_playwright() as p:
        b=await p.chromium.launch()
        for w in (1440,1920,1024,390):
            pg=await b.new_page(viewport={'width':w,'height':900}); errs=[]; pg.on('pageerror',lambda e:errs.append(str(e)))
            await pg.goto('file:///home/claude/html/Veyra_Police_HUD_Compare_v1.1.html'); await pg.wait_for_timeout(1200)
            clipped=await pg.evaluate('''[...document.querySelectorAll('.icon-grid *, #sourceMeta, .sec-head *, .cmp td, .grp *')].filter(e=>e.children.length==0&&e.scrollWidth>e.clientWidth+1&&getComputedStyle(e).overflow!='visible').map(e=>e.className+':'+e.textContent.slice(0,30))''')
            sw=await pg.evaluate('document.documentElement.scrollWidth')
            print(w,'errs',errs,'sw',sw,'clipped',clipped[:8])
            if w==1440:
                await pg.screenshot(path='pc_full.png',full_page=True)
                await pg.wait_for_timeout(5500); await pg.locator('.hero').screenshot(path='hero_t6.png')
            await pg.close()
        await b.close()
asyncio.run(main())
