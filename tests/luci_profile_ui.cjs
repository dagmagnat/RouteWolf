// Actual LuCI view and CSS in Chromium; RPC and LuCI forms use isolated fixtures.
// NODE_PATH must contain Playwright. RW_BROWSER optionally selects a local browser.
const { chromium } = require('playwright');
const fs = require('fs');
const path = require('path');
const assert = require('assert/strict');

(async () => {
    const dir = path.join(__dirname, '../luci-app-routewolf/htdocs/luci-static/resources/view/routewolf/');
    const source = fs.readFileSync(dir + 'manage.js', 'utf8');
    const css = fs.readFileSync(dir + 'manage.css', 'utf8');
    const browser = await chromium.launch({ ...(process.env.RW_BROWSER ? { executablePath: process.env.RW_BROWSER } : {}), headless: true });
    try {
        const page = await browser.newPage({ viewport: { width: 1280, height: 1000 } });
        await page.route('http://rw.test/**', r => r.fulfill({ contentType: 'text/html', body: '<body style="background:#222;color:#ddd;font:14px Arial;margin:24px"></body>' }));
        await page.goto('http://rw.test/');
        await page.evaluate(async ({ source, css }) => {
            const style = document.createElement('style'); style.textContent = css; document.head.append(style);
            String.prototype.format = function (...a) { let i = 0; return this.replace(/%[sd]/g, () => a[i++]); };
            window.modalCount = 0; window.calls = [];
            const delay = window.setTimeout.bind(window);
            window.setTimeout = (fn, ms, ...args) => delay(fn, window.fastPoll && ms === 1000 ? 5 : ms, ...args);
            window.state = { project_auth: true, active_profile: 'a', backup_profile: 'b', link_state: 'active', protocol: 'amneziawg', tunnel: 'awgui0', ram: 40, version: 'v60-luci', channel: 'testing', paused: false, interfaces: [] };
            const records = { ui: { preferred_profile: 'a', domains: 'existing.example', exclude_domains: 'old.example' }, a: { '.name': 'a', '.type': 'profile', name: 'AWG A', protocol: 'amneziawg' }, b: { '.name': 'b', '.type': 'profile', name: 'AWG B', protocol: 'amneziawg' } };
            const E = (tag, attrs, children) => {
                const n = document.createElement(tag);
                for (const [k, v] of Object.entries(attrs || {})) {
                    if (v == null) continue;
                    if (typeof v === 'function') n.addEventListener(k, v);
                    else if (k === 'class') n.className = v;
                    else if (k in n) n[k] = v;
                    else n.setAttribute(k, v);
                }
                for (const c of [children ?? []].flat(Infinity)) if (c != null) n.append(c.nodeType ? c : document.createTextNode(String(c)));
                return n;
            };
            const uci = { get: (_c, s, k) => k ? records[s]?.[k] : records[s]?.['.type'], sections: (_c, t) => Object.values(records).filter(x => x['.type'] === t), set: (_c, s, k, v) => { (records[s] ??= {})[k] = v; }, save: async () => {}, load: async () => {}, unload() {} };
            const rpc = { declare: ({ method }) => async (...args) => {
                switch (method) {
                case 'status': return structuredClone(window.state);
                case 'awg_support': return {};
                case 'interfaces': return { interfaces: [] };
                case 'preflight':
                    if (window.failPreflight) throw new Error('Preflight unavailable');
                    return { missing: ['kmod-amneziawg'] };
                case 'job':
                    if (args[0] === 'local_lists')
                        window.appliedLists = structuredClone(records.ui);
                    window.testJob = args;
                    window.calls.push(args);
                    return true;
                case 'job_status':
                    if (window.longPolls > 0) { window.longPolls--; return { running: true, phase: 'packages' }; }
                    if (window.reconnects > 0) { window.reconnects--; throw new Error('Connection interrupted'); }
                    if (window.holdJob) return { running: true, phase: 'packages' };
                    if (window.failJob) return { running: false, result: '1', reason: 'package-install', action: window.testJob[0] };
                    if (window.testJob[0] === 'profile_off') window.state.manual_off = window.testJob[1];
                    if (window.testJob[0] === 'profile_on') window.state.manual_off = '';
                    if (window.testJob[0] === 'activate') window.state.active_profile = window.testJob[1];
                    else if (window.testJob[0] === 'backup') window.state.backup_profile = window.testJob[1] === 'none' ? '' : window.testJob[1];
                    else if (window.testJob[0] === 'clear_primary') { window.state.active_profile = ''; window.state.tunnel = ''; }
                    return { running: false, result: '0', action: window.testJob[0], phase: 'done' };
                case 'library': {
                    if (args[0] === 'ipv4') return { entries: [{ value: '11.0.0.0/8' }], total: 1 };
                    if (args[0] !== 'domains') return { entries: [], total: 0 };
                    const records = ['library.example', 'old.example', ...Array.from({ length: 148 }, (_, i) => `domain-${i}.example`),
                        'second-page.example', 'keep.example'];
                    const start = Number(args[2]);
                    return { entries: records.slice(start, start + Number(args[4])).map(value => ({ value })), total: records.length };
                }
                default: return {};
                }
            } };
            class Map {
                section() { return this.grid = { renderRowActions() { return E('td', {}, [E('div', {}, [E('button', {}, ['Изменить'])])]); }, option() { return { value() {}, depends() {} }; }, handleModalCancel: async () => {} }; }
                async render() { return E('div', { class: 'cbi-section' }, [E('h3', {}, ['Профили туннелей']), E('table', { class: 'table' }, [E('tr', {}, [E('td', {}, ['AWG A']), this.grid.renderRowActions('a'), this.grid.renderRowActions('b')])]), E('div', { class: 'cbi-section-create' }, [E('button', { class: 'cbi-button cbi-button-add' }, ['Добавить профиль'])])]); }
            }
            const ui = {
                createHandlerFn: (obj, fn) => fn.bind(obj),
                showModal(title, children, classes) {
                    window.modalCount++;
                    const modal = E('section', { id: 'modal', class: classes, role: 'dialog', 'aria-modal': 'true' }, [E('h3', {}, [title]), ...children]);
                    modal.style.cssText = 'position:fixed;inset:10% auto auto 50%;transform:translateX(-50%);background:#292929;color:#ddd;padding:24px;z-index:100;box-shadow:0 0 0 100vmax #0009';
                    document.body.append(modal);
                },
                hideModal() { document.getElementById('modal')?.remove(); },
                addNotification() {}, changes: { init: async () => {} }, Dropdown: class { render() { return E('select'); } }
            };
            const L = { resource: () => 'data:text/css,', toArray: x => x == null ? [] : Array.isArray(x) ? x : [x] };
            const app = new Function('view', 'form', 'rpc', 'ui', 'uci', 'poll', 'geoCatalog', 'E', 'L', '_', source)({ extend: x => x }, { Map }, rpc, ui, uci, { add() {} }, {}, E, L, x => x);
            const choice = new Function('E', source.slice(source.indexOf('function serverChoice('),
                source.indexOf('function subscriptionExpiry(')) + 'return serverChoice;')(E);
            const named = choice({ label: '🇩🇪 Berlin', named: true, protocol: 'vless', engine: 'vless' });
            const plain = choice({ label: 'example.org:443', transport: 'hysteria2', protocol: 'hysteria2', engine: 'singbox' });
            if (!named.querySelector('.rw-server-flag') || named.textContent.trim() !== 'Berlin · VLESS' ||
                plain.textContent !== 'example.org:443' ||
                !source.includes('options[node.id] = serverChoice(node);')) throw Error('Server choice rendering failed');
            const modal = E('div');
            const mockUI = {
                showModal: (_, parts) => modal.append(...parts),
                Dropdown: class {
                    constructor(value, options) { this.options = options; this.getValue = () => value; }
                    render() { return E('div', {}, Object.values(this.options)); }
                }
            };
            const sample = async () => ({ nodes: [
                {id:'b',engine:'singbox',protocol:'vless',label:'Rome',named:true},
                {id:'a',engine:'vless',protocol:'hysteria2',label:'Paris',named:true}
            ] });
            const dialog = new Function('E','ui','uci','settings','listNodes','_',
                source.slice(source.indexOf('function button('),source.indexOf('function activateTabs(')) +
                source.slice(source.indexOf('function serverChoice('),source.indexOf('return view.extend(')) +
                'return serverDialog;')(E,mockUI,{get:()=> 'singbox'},'test',sample,x=>x);
            await dialog('profile');
            const tabs = modal.querySelectorAll('.rw-engine-tabs button');
            if (tabs.length !== 2 || tabs[0].textContent !== 'Xray (1)' || !modal.textContent.includes('Rome')) throw Error(modal.textContent);
            tabs[0].click();
            if (!modal.textContent.includes('Paris') || /hysteria|hy2/i.test(modal.textContent) || modal.textContent.includes('Rome')) throw Error('engine filter');
            document.body.append(await app.render([window.state, {}, {}]));
        }, { source, css });

        await page.locator('#rw-tab-profiles').click();
        const toggle = page.locator('[data-rw-toggle="a"]');
        assert.equal(await toggle.textContent(), 'Отключить');
        assert.equal(await toggle.evaluate(el => getComputedStyle(el).backgroundColor), 'rgb(167, 47, 59)');
        page.once('dialog', d => d.accept());
        await toggle.click();
        await page.waitForFunction(() => document.querySelector('[data-rw-toggle="a"]').textContent === 'Включить');
        assert.equal(await toggle.evaluate(el => getComputedStyle(el).backgroundColor), 'rgb(38, 119, 69)');
        assert.deepEqual(await page.evaluate(() => window.testJob), ['profile_off', 'a']);
        await toggle.click();
        await page.waitForFunction(() => document.querySelector('[data-rw-toggle="a"]').textContent === 'Отключить');
        assert.equal(await toggle.evaluate(el => getComputedStyle(el).backgroundColor), 'rgb(167, 47, 59)');
        assert.deepEqual(await page.evaluate(() => window.testJob), ['profile_on', 'a']);
        await page.evaluate(() => { window.calls.length = 0; });

        await page.locator('#rw-tab-service').click();
        await page.getByRole('button', { name: 'Проверить VPN', exact: true }).click();
        await page.waitForFunction(() => document.querySelector('.rw-job-badge').textContent === 'VPN отвечает');
        assert.equal(await page.evaluate(() => window.testJob[0]), 'probe_vpn');

        await page.locator('#rw-tab-lists').click();
        const boxes = await page.locator('.rw-list-actions button').evaluateAll(ns => ns.map(n => { const b = n.getBoundingClientRect(); return { text: n.textContent, x: b.x, y: b.y, w: b.width }; }));
        assert.equal(boxes.length, 3); assert.equal(boxes[0].y, boxes[2].y); assert(boxes[2].text.endsWith('?'));
        const cols = await page.locator('.rw-list-grid').first().locator(':scope > div').evaluateAll(ns => ns.map(n => { const b = n.getBoundingClientRect(); return { x: b.x, w: b.width }; }));
        cols.forEach((b, i) => { assert(Math.abs(b.x - boxes[i].x) < 1); assert(Math.abs(b.w - boxes[i].w) < 1); });

        const modal = page.locator('#modal');
        const editor = page.getByRole('button', { name: 'Редактировать списки', exact: true });
        const domainColumn = page.locator('.rw-list-grid').first().locator(':scope > div').first();
        const domains = domainColumn.getByRole('textbox', { name: 'Домены', exact: true });
        await page.waitForFunction(() => document.querySelector('.rw-list-grid textarea').value.includes('library.example'));
        const initial = await domains.inputValue();
        assert(initial.includes('existing.example') && !initial.includes('old.example'));
        assert.equal(await domains.isEditable(), false);
        await editor.click();
        await domains.fill('discarded.example');
        await page.getByRole('button', { name: 'Отмена', exact: true }).click();
        await page.waitForFunction(() => document.querySelector('.rw-list-grid textarea').value.includes('library.example'));
        assert.equal(await domains.inputValue(), initial);
        assert.equal(await page.evaluate(() => window.appliedLists), undefined);

        await editor.click();
        await page.setViewportSize({ width: 390, height: 900 });
        const saveLists = page.getByRole('button', { name: 'Сохранить и применить', exact: true });
        const editorBox = await saveLists.boundingBox();
        assert(editorBox.x >= 0 && editorBox.x + editorBox.width <= 390);
        await page.setViewportSize({ width: 1280, height: 1000 });
        await domains.fill(initial.split('\n').filter(line => line !== 'library.example').concat('new.example').join('\n'));
        await page.getByRole('textbox', { name: 'IPv4 / CIDR', exact: true }).fill('192.0.2.0/24');
        await page.getByRole('textbox', { name: 'IPv6 / CIDR', exact: true }).fill('2001:db8::/48');
        await domainColumn.getByRole('button', { name: 'Дальше', exact: true }).click();
        await domains.fill('keep.example');
        await domainColumn.getByRole('button', { name: 'Назад', exact: true }).click();
        await page.waitForFunction(() => document.querySelector('.rw-list-grid textarea').value.includes('new.example'));
        assert(!(await domains.inputValue()).split('\n').includes('library.example'));
        await saveLists.click();
        await page.waitForFunction(() => window.appliedLists &&
            document.querySelector('.rw-job-badge').textContent === 'Готово');
        const lists = await page.evaluate(() => window.appliedLists);
        assert.equal(lists.project_lists, '1');
        assert.equal(lists.domains, 'existing.example\nnew.example');
        assert.equal(lists.ipv4, '192.0.2.0/24');
        assert.equal(lists.exclude_ipv4, '11.0.0.0/8');
        assert.equal(lists.ipv6, '2001:db8::/48');
        assert.equal(lists.exclude_domains, 'old.example\nlibrary.example\nsecond-page.example');
        assert.deepEqual(await page.evaluate(() => window.calls), [['probe_vpn', ''], ['local_lists', '']]);
        await page.getByRole('combobox', { name: 'Источник списков' }).selectOption('local');
        assert.equal(await domains.inputValue(), 'existing.example\nnew.example');
        await page.evaluate(() => { window.calls.length = 0; window.modalCount = 0; });

        await page.locator('#rw-tab-profiles').click();
        await page.selectOption('#rw-primary-profile', 'b');
        assert.equal(await page.locator('#rw-backup-profile').inputValue(), 'a');
        await page.evaluate(() => window.holdJob = true);
        await page.getByRole('button', { name: 'Применить профили', exact: true }).click();
        assert.equal(await page.evaluate(() => window.modalCount), 1);
        assert(await modal.getByRole('button', { name: 'Закрыть', exact: true }).isDisabled());
        assert(await page.locator('.rw-luci').evaluate(n => n.inert));
        await page.keyboard.press('Escape'); assert.equal(await modal.count(), 1);
        await page.evaluate(() => document.querySelector('#rw-tab-lists').click());
        assert.equal(await page.locator('#rw-tab-profiles').getAttribute('aria-selected'), 'true');
        await page.keyboard.press('Tab'); assert(await modal.evaluate(n => n.contains(document.activeElement)));
        await page.waitForFunction(() => document.querySelector('.rw-job-badge').textContent.includes('kmod-amneziawg'));
        const badge = await page.locator('.rw-job-badge').evaluate(n => ({ text: n.textContent, bg: getComputedStyle(n).backgroundColor, radius: getComputedStyle(n).borderRadius }));
        assert.equal(badge.radius, '7px'); assert.notEqual(badge.bg, 'rgba(0, 0, 0, 0)');
        await modal.locator('summary').click(); assert((await modal.locator('pre').textContent()).includes('kmod-amneziawg'));
        if (process.env.RW_SCREENSHOTS) await page.screenshot({ path: path.join(process.env.RW_SCREENSHOTS, 'activation-desktop.png'), fullPage: true });
        await page.setViewportSize({ width: 390, height: 900 });
        const modalBox = await modal.boundingBox();
        assert(modalBox.x >= 0 && modalBox.x + modalBox.width <= 390);
        if (process.env.RW_SCREENSHOTS) await page.screenshot({ path: path.join(process.env.RW_SCREENSHOTS, 'activation-mobile.png'), fullPage: true });
        await page.setViewportSize({ width: 1280, height: 1000 });
        await page.evaluate(() => { window.reconnects = 1; window.holdJob = false; });
        await page.waitForFunction(() => document.querySelector('#modal [role="status"]').textContent.includes('Перезапуск сети'));
        assert(await modal.getByRole('button', { name: 'Закрыть', exact: true }).isDisabled());
        await page.waitForFunction(() => document.querySelector('.rw-profile-progress')?.dataset.state === 'done');
        assert.deepEqual(await page.evaluate(() => window.calls), [['activate', 'b'], ['backup', 'a']]);
        assert.equal(await page.evaluate(() => window.state.backup_profile), 'a');
        assert((await modal.locator('pre').textContent()).includes('Резервный профиль'));
        await modal.getByRole('button', { name: 'Закрыть', exact: true }).click();
        assert.equal(await page.locator('.rw-luci').evaluate(n => n.inert), false);

        await page.selectOption('#rw-primary-profile', '');
        await page.getByRole('button', { name: 'Снять основной профиль', exact: true }).click();
        await page.waitForFunction(() => document.querySelector('.rw-profile-progress')?.dataset.state === 'done');
        assert.equal(await page.evaluate(() => window.state.active_profile), '');
        await page.keyboard.press('Escape'); assert.equal(await modal.count(), 0);

        await page.selectOption('#rw-primary-profile', 'b');
        await page.evaluate(() => window.failJob = true);
        await page.getByRole('button', { name: 'Активировать профиль', exact: true }).click();
        await page.waitForFunction(() => document.querySelector('.rw-profile-progress')?.dataset.state === 'error');
        assert((await modal.locator('[role="alert"]').textContent()).includes('Не удалось установить компоненты'));
        assert(await modal.getByRole('button', { name: 'Закрыть', exact: true }).isEnabled());
        await modal.locator('summary').click(); assert((await modal.locator('pre').textContent()).includes('Ошибка'));
        await modal.getByRole('button', { name: 'Закрыть', exact: true }).click();

        const previousCalls = await page.evaluate(() => window.calls.length);
        await page.evaluate(() => { window.failJob = false; window.failPreflight = true; });
        await page.getByRole('button', { name: 'Активировать профиль', exact: true }).click();
        await page.waitForFunction(() => document.querySelector('.rw-profile-progress')?.dataset.state === 'error');
        assert.equal(await page.evaluate(() => window.calls.length), previousCalls);
        assert.equal(await modal.locator('[role="alert"]').textContent(), 'Preflight unavailable');
        await modal.getByRole('button', { name: 'Закрыть', exact: true }).click();

        // A slow worker can exceed the old 150 polls without being reported as failed.
        await page.evaluate(() => { window.failPreflight = false; window.fastPoll = true; window.longPolls = 155; });
        await page.getByRole('button', { name: 'Активировать профиль', exact: true }).click();
        await page.waitForFunction(() => document.querySelector('.rw-profile-progress')?.dataset.state === 'done');
        assert.equal(await page.evaluate(() => window.longPolls), 0);
        assert(await modal.locator('[role="alert"]').isHidden());
        await modal.getByRole('button', { name: 'Закрыть', exact: true }).click();

        await page.locator('.rw-luci').evaluate(n => n.style.maxWidth = '760px');
        const tabs = await page.locator('.rw-tabs button').evaluateAll(ns => ns.map(n => { const b = n.getBoundingClientRect(); return { x: b.x, y: b.y, right: b.right, bottom: b.bottom, scroll: n.scrollWidth, width: n.clientWidth }; }));
        for (let i = 0; i < tabs.length; i++) {
            assert(tabs[i].scroll <= tabs[i].width);
            for (let j = i + 1; j < tabs.length; j++) assert(tabs[i].right <= tabs[j].x || tabs[j].right <= tabs[i].x || tabs[i].bottom <= tabs[j].y || tabs[j].bottom <= tabs[i].y);
        }
        await page.setViewportSize({ width: 390, height: 900 }); await page.locator('#rw-tab-lists').click();
        assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
        if (process.env.RW_SCREENSHOTS) await page.screenshot({ path: path.join(process.env.RW_SCREENSHOTS, 'lists-mobile.png'), fullPage: true });
        console.log('PASS: library edits and one-click apply, profile progression and errors, navigation lock, tabs and mobile width');
    } finally { await browser.close(); }
})().catch(err => { console.error(err); process.exit(1); });
