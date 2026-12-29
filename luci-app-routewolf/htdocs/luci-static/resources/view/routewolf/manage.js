'use strict';
'require view';
'require form';
'require rpc';
'require ui';
'require uci';
'require poll';
'require view.routewolf.geo-catalog as geoCatalog';

const protocols = {
    amneziawg: 'AmneziaWG',
    wireguard: 'WireGuard',
    openvpn: 'OpenVPN',
    singbox: 'sing-box',
    vless: 'Xray (VLESS, Hysteria 2)',
    outline: 'Outline'
};

const routeNames = {
    routewolf: _('Только списки через VPN'),
    inverse: _('Списки напрямую, остальное через VPN'),
    full: _('Весь интернет через VPN'),
    json: _('Правила из JSON-подписки'),
    none: _('Туннель не настроен')
};

const status = rpc.declare({ object: 'routewolf_ui', method: 'status', reject: true });
const awgSupport = rpc.declare({ object: 'routewolf_ui', method: 'awg_support', reject: true });
const startup = rpc.declare({ object: 'routewolf_ui', method: 'startup', params: ['action'], reject: true, expect: { ok: false } });
const codeUpdates = rpc.declare({ object: 'routewolf_ui', method: 'code_updates', params: ['action'], reject: true, expect: { ok: false } });
const commitProfiles = rpc.declare({ object: 'uci', method: 'commit', params: ['config'], reject: true });

const jobStart = rpc.declare({ object: 'routewolf_ui', method: 'job', params: ['action', 'profile'], reject: true, expect: { ok: false } });
const jobStatus = rpc.declare({ object: 'routewolf_ui', method: 'job_status', reject: true });
const listNodes = rpc.declare({ object: 'routewolf_ui', method: 'nodes', params: ['profile'], reject: true });
const preflight = rpc.declare({ object: 'routewolf_ui', method: 'preflight', params: ['profile', 'role'], reject: true });
const listComponents = rpc.declare({ object: 'routewolf_ui', method: 'components', reject: true });
const installedInterfaces = rpc.declare({ object: 'routewolf_ui', method: 'interfaces', reject: true });
const jobPhases = {
    preflight: _('Проверка профиля'),
    packages: _('Загрузка и установка компонентов'),
    download: _('Загрузка подписки'),
    config: _('Проверка конфигурации'),
    'network-restart': _('Перезапуск сети. Связь с роутером может ненадолго пропасть.'),
    start: _('Запуск туннеля'),
    verify: _('Проверка соединения'),
    done: _('Готово')
};
const jobErrors = {
    'profile-disabled': _('Сначала включите этот профиль в таблице туннелей.'),
    'profile-toggle': _('Не удалось изменить состояние профиля. Проверьте несохранённые изменения.'),
    'reserve-required': _('Нужен включённый и настроенный резерв. Если идёт проверка туннеля, повторите позже.'),
    'manual-hold': _('Перед сменой профилей включите основной профиль в таблице туннелей.'),
    'subscription-unavailable': _('Нет запущенной HTTPS-подписки для проверки.'),
    'invalid-profile': _('Проверьте адрес, ключи и режим запуска сохранённого профиля.'),
    'service-profile-in-use': _('Этот профиль используется сервисным маршрутом. Сначала уберите его из сервисного пула и примените изменения.'),
    'service-routes': _('Не удалось применить сервисные маршруты. Проверьте отдельные клиентские ключи, категории, свободную память и совместимость профилей.'),
    'singbox-ram': _('Недостаточно ОЗУ для sing-box. Нужен роутер класса 128 МиБ.'),
    'singbox-available': _('Недостаточно доступной ОЗУ для sing-box. Освободите память до 16 МиБ.'),
    'singbox-space': _('Для работы установленного sing-box требуется 12 МиБ свободного места во flash.'),
    'singbox-install-space': _('Для установки sing-box нужен запас 40 МиБ во flash. Проверьте свободное место в разделе «Система → Пакеты».'),
    'package-install': _('Не удалось установить компоненты. Проверьте DNS, доступ к репозиторию OpenWrt и свободное место.'),
    'awg-custom-build': _('Для этой прошивки нужна отдельная сборка AmneziaWG под точное ядро. Готовый пакет стандартной OpenWrt использовать нельзя.'),
    'awg-version': _('Версия AmneziaWG на роутере не поддерживает параметры этого конфига. После обновления модуля может потребоваться перезагрузка роутера.'),
    'awg-profile-too-new': _('Для этой OpenWrt в подключённых источниках нет нужной версии AWG. Выберите конфиг версии, указанной в подсказке поддержки AmneziaWG.'),
    'source-download': _('Не удалось загрузить подписку или её компоненты. Проверьте ссылку и доступ в интернет.'),
    'config-invalid': _('Профиль не прошёл проверку формата или содержит неподдерживаемые параметры.'),
    'subscription-format': _('Подписка загружена. В ней не удалось найти совместимые серверы или прочитать её правила. Проверьте формат подписки и выбранную маршрутизацию.'),
    'engine-config': _('Установленный sing-box отклонил конфигурацию. Проверьте поддержку протокола и транспорта в этой версии.'),
    'xray-config': _('Xray отклонил конфигурацию VLESS. Проверьте параметры ссылки и поддержку TUN в установленной версии xray-core.'),
    'insufficient-proxy-ram': _('Для sing-box, Xray и Outline нужно не менее 64 МиБ RAM по данным Linux. Выберите AmneziaWG, WireGuard или OpenVPN.'),
    'tunnel-start': _('Интерфейс туннеля не удалось запустить.'),
    'tunnel-unreachable': _('Туннель запустился, но проверка связи не прошла.'),
    'network-restart-required': _('После перезапуска сети OpenWrt не загрузил протокол. Перезагрузите роутер через «Система → Перезагрузка» и повторите активацию.'),
    'network-not-ready': _('После перезапуска сети LAN или маршрут WAN ещё недоступен. Проверьте подключение к интернету и повторите активацию.'),
    'components-read': _('Не удалось прочитать список установленных пакетов.'),
    'components-in-use': _('Один из выбранных компонентов используется. Обновите список и повторите попытку.'),
    'components-remove': _('Менеджер пакетов не удалил все выбранные пакеты. Возможна зависимость другого приложения.'),
    'profile-in-use': _('Сначала переключите основной профиль или снимите назначение резерва.'),
    'profile-remove': _('Не удалось удалить профиль. Проверьте несохранённые изменения и повторите попытку.'),
    'clear-primary': _('Не удалось снять основной профиль. Проверьте состояние туннеля и повторите попытку.'),
    'interface-changed': _('Интерфейс OpenWrt изменился или больше не существует. Обновите список.'),
    'interface-default': _('Интерфейс уже задаёт маршрут по умолчанию в OpenWrt. Для него доступен режим всего трафика.'),
    'route-unavailable': _('Туннель поднят, но маршрут через него недоступен.'),
    'profile-dns': _('Не удалось подключить DNS профиля. Проверьте IP-адреса и конфигурацию dnsmasq.'),
    'backup-transition': _('Резервный профиль работает или переключается. Дождитесь завершения проверки либо отключите резерв в «Профилях».'),
    'vpn-down': _('Туннель выключен или ещё не поднялся.'),
    'wan-busy': _('Идёт проверка подключений. Через несколько секунд обновите снимок.'),
    'wan-missing': _('Нет маршрута в интернет. Проверьте подключение провайдера.'),
    'vpn-busy': _('Идёт автоматическая проверка VPN. Повторите через минуту.'),
    'vpn-probe-unavailable': _('Не удалось создать отдельный маршрут для проверки VPN.'),
    'vpn-no-response': _('Нет ответа через VPN. Проверьте туннель и доступность контрольных адресов.'),
    'runtime-missing': _('Не хватает файлов RouteWolf. Запустите установщик по SSH и выберите режим LuCI.'),
    'update-failed': _('Не удалось проверить стабильный выпуск. Подробности доступны по SSH через rw updates status.'),
    'update-schedule': _('Обновление завершилось, но восстановить расписание списков не удалось.'),
    paused: _('Сначала включите маршрутизацию кнопкой рядом с вкладками.')
};

const listSchedule = rpc.declare({ object: 'routewolf_ui', method: 'list_schedule', params: ['action'], reject: true, expect: { ok: false } });
const libraryPage = rpc.declare({ object: 'routewolf_ui', method: 'library', params: ['kind', 'query', 'offset', 'group', 'limit'], reject: true });
const geoData = rpc.declare({ object: 'routewolf_ui', method: 'geodata', params: ['kind', 'category'], reject: true });
const listReport = rpc.declare({ object: 'routewolf_ui', method: 'list_report', reject: true, expect: { report: '' } });
const settings = 'routewolf_ui';
const localLists = [
    ['domains', _('Домены'), 'example.org'],
    ['ipv4', _('IPv4 / CIDR'), '203.0.113.7\n198.51.100.0/24'],
    ['ipv6', _('IPv6 / CIDR'), '2001:db8::/48']
];

const libraryGroups = [
    ['all', _('Вся библиотека')],
    ['4pda', '4PDA'],
    ['youtube', 'YouTube'],
    ['telegram', 'Telegram'],
    ['meta', _('Meta · Instagram, WhatsApp, Facebook')],
    ['ai', _('Искусственный интеллект')], ['discord', 'Discord']
];
const linkStates = {
    active: [_('Активен'), 'on'],
    waiting: [_('Ожидает трафика'), 'waiting'],
    up: [_('Интерфейс поднят'), 'on'],
    paused: [_('Выключен · WAN'), 'off'],
    fallback: [_('Переключён на WAN'), 'off'],
    backup: [_('Резерв подключён'), 'on'],
    down: [_('Остановлен'), 'off'],
    none: [_('Без туннеля'), 'off']
};
const backupStates = {
    disabled: _('Резерв отключён'),
    active: _('Резерв подключён'),
    checking: _('Через WAN · проверяется основной профиль'),
    waiting: _('В ожидании'),
    wan: _('Через WAN · резерв проверяется'),
    idle: _('Ожидает основной профиль'),
    conflict: _('Этот ключ уже используется другим интерфейсом')
};
const pageSize = 35;
const bulkPageSize = 150;
const maxListBytes = 24576;

function button(label, callback, accent) {
    const node = E('button', {
        class: 'btn cbi-button ' + (accent === 'danger' ? 'cbi-button-negative' : accent ? 'cbi-button-positive' : 'cbi-button-action'),
        type: 'button',
        click: callback
    }, [label]);
    if (accent === 'enable' || accent === 'disable') node.dataset.action = accent;
    return node;
}

function activateTabs(tabs, title, progress, toggle, feedback) {
    const buttons = [];
    const panels = [];
    const names = tabs.map(([id]) => id);
    const select = (index, focus) => {
        buttons.forEach((item, i) => {
            item.setAttribute('aria-selected', String(i === index));
            item.tabIndex = i === index ? 0 : -1;
            panels[i].hidden = i !== index;
        });
        tabs[index][3]?.();
        history.replaceState(null, '', '#' + names[index]);
        if (focus)
            buttons[index].focus();
    };
    tabs.forEach(([id, title, content], index) => {
        const item = E('button', { class: 'rw-tab', type: 'button', click: () => select(index, false) }, [title]);
        item.id = 'rw-tab-' + id;
        item.setAttribute('role', 'tab');
        item.setAttribute('aria-controls', 'rw-panel-' + id);
        item.addEventListener('keydown', event => {
            const keys = {ArrowRight: (index + 1) % tabs.length, ArrowLeft: (index + tabs.length - 1) % tabs.length,
                Home: 0, End: tabs.length - 1};
            if (keys[event.key] === undefined)
                return;
            event.preventDefault();
            select(keys[event.key], true);
        });
        buttons.push(item);
        panels.push(E('section', { class: 'rw-panel', id: 'rw-panel-' + id, role: 'tabpanel', 'aria-labelledby': item.id }, [content]));
    });
    select(Math.max(0, names.indexOf(location.hash.slice(1))), false);
    return E('div', {}, [
        E('div', { class: 'rw-toolbar' }, [title,
            E('nav', { class: 'rw-tabs', role: 'tablist', 'aria-label': 'RouteWolf' }, buttons),
            progress, toggle
        ]),
        feedback, ...panels
    ]);
}

function formatHandshake(timestamp) {
    if (!timestamp)
        return _('Нет данных');
    return new Date(timestamp * 1000).toLocaleString();
}

function actionRow(title, description, change, state, showError) {
    const button = E('button', {
        class: 'cbi-button rw-control-toggle', type: 'button', 'data-action': state ? 'disable' : 'enable'
    },
        state ? _('Выключить') : _('Включить'));

    button.addEventListener('click', async () => {
        const next = !state;
        button.disabled = true;
        try {
            if (!await change(next ? 'enable' : 'disable'))
                return;
            state = next;
            button.dataset.action = state ? 'disable' : 'enable';
            button.textContent = state ? _('Выключить') : _('Включить');
        }
        catch (error) {
            showError(error.message);
        }
        finally {
            button.disabled = false;
        }
    });

    return E('div', { class: 'rw-control' }, [
        E('div', {}, [E('strong', {}, [title]), E('span', { class: 'rw-control-description' }, [description])]),
        button
    ]);
}

function statusBadge(state) {
    const [label, tone] = linkStates[state] || linkStates.none;
    return E('span', { class: 'rw-badge', 'data-state': tone }, [label]);
}

function tunnelCommand(state, profile) {
    if (state.paused) return 'resume';
    if (state.tunnel) return state.link_state === 'down' ? 'repair' : 'pause';
    return profile ? 'activate' : 'choose';
}

function memoryLine(total, available) {
    if (!(total > 0 && available >= 0 && available <= total)) return '—';
    return _('Всего %s · занято %s · доступно %s МиБ').format(
        (total / 1024).toFixed(1), ((total - available) / 1024).toFixed(1), (available / 1024).toFixed(1));
}

function statusPanel(result) {
    if (!result.project_auth)
        return E('p', { class: 'alert-message warning' }, [_('Сервис RouteWolf на роутере не найден.')]);

    const tunnel = [protocols[result.protocol], result.tunnel].filter(Boolean).join(' · ');
    const primary = [
        [_('Маршрутизация'), result.paused ? _('Через WAN') : routeNames[result.backup_mode || result.mode] || '—'],
        [_('Интернет по умолчанию'), result.wan_device || '—']
    ];
    const ram = result.ram;
    const memory = Number.isInteger(ram) && ram >= 0 && ram <= 100
        ? '%s %d%% · %s %d%%'.format(_('Занято'), ram, _('Свободно'), 100 - ram) : '—';
    const wireGuard = result.protocol === 'wireguard' || result.protocol === 'amneziawg';
    const subscription = result.tunnel === 'rwsub0';
    const tunnelFact = wireGuard
        ? [_('Последнее рукопожатие'), formatHandshake(result.handshake)]
        : [subscription ? _('Проверка туннеля') : _('Состояние туннеля'),
            subscription && result.link_state === 'active'
                ? _('Связь подтверждена') : (linkStates[result.link_state] || linkStates.none)[0]];
    const facts = [
        [_('Версия'), result.version || '—'],
        [_('Нагрузка за минуту'), result.load || '—'],
        ...(result.ram_mapped_kb >= result.ram_total_kb && result.ram_mapped_kb > 0 ?
            [[_('ОЗУ по карте памяти'), (result.ram_mapped_kb / 1024).toFixed(1) + ' МиБ']] : []),
        [_('Оперативная память'), result.ram_total_kb ? memoryLine(result.ram_total_kb, result.ram_available_kb) : memory],
        ...(result.nand_mb > 0 ? [[_('Flash NAND'), result.nand_mb + ' МиБ']] : result.flash_extent_kb > 0 ? [[_('Flash по разметке MTD'), (result.flash_extent_kb / 1024).toFixed(1) + ' МиБ']] : []),
        [_('Раздел пакетов'), memoryLine(result.disk_total_kb, result.disk_available_kb)],
        tunnelFact
    ];
    const interfaces = (result.interfaces || []).map(item => E('div', { class: 'rw-interface' }, [
        E('span', {}, [protocols[item.protocol] || _('Туннель'), ' · ', item.name, item.selected ? ' • ' + _('RouteWolf') : '']),
        statusBadge(item.state)
    ]));

    return E('div', {}, [
        E('div', { class: 'rw-cards' }, [
            E('div', { class: 'rw-card rw-state-card' }, [
                E('span', { class: 'rw-card-label' }, [_('Состояние RouteWolf')]),
                statusBadge(result.link_state)
            ]),
            ...primary.map(([label, value]) => E('div', { class: 'rw-card' }, [
                E('span', { class: 'rw-card-label' }, [label]), E('strong', {}, [value])
            ]))
        ]),
        E('dl', { class: 'rw-facts' }, facts.map(([label, value]) => E('div', {}, [
            E('dt', {}, [label]), E('dd', {}, [value])
        ]))),
        E('div', { class: 'rw-interfaces', 'aria-label': _('Настроенные интерфейсы') },
            interfaces.length ? interfaces : [E('span', {}, [tunnel || _('Профиль пока не выбран')])]),
        result.backup_profile ? E('p', { class: 'rw-list-hint' }, [
            _('Резервный профиль'), ' · ', uci.get(settings, result.backup_profile, 'name') || '—',
            ' · ', backupStates[result.backup_state] || backupStates.waiting
        ]) : ''
    ]);
}

function subscriptionSchedule(action, save, showError) {
    const label = _('Обновление подписок');
    const presets = [
        ['60', _('Раз в час')], ['120', _('Раз в два часа')],
        ['30', _('Раз в 30 минут')], ['15', _('Раз в 15 минут')],
        ['10', _('Раз в 10 минут')], ['5', _('Раз в 5 минут')],
        ['custom', _('Свой интервал')], ['0', _('Выключено')]
    ];
    const valid = value => /^[1-9][0-9]{0,3}$/.test(value) && Number(value) >= 5 && Number(value) <= 1440;
    const current = uci.get(settings, 'ui', 'subscription_refresh_minutes') || '60';
    const interval = current === '0' || valid(current) ? current : '60';
    const choice = E('select', { 'aria-label': label }, presets.map(([value, name]) => E('option', { value }, [name])));
    choice.value = presets.some(([value]) => value === interval) ? interval : 'custom';
    const minutes = E('input', {
        type: 'number', min: 5, max: 1440, step: 1, value: interval === '0' ? '60' : interval,
        'aria-label': _('Интервал обновления в минутах')
    });
    const custom = E('label', { class: 'rw-subscription-custom', hidden: choice.value !== 'custom' }, [minutes, _('мин')]);
    const message = E('span', { role: 'status' });
    choice.addEventListener('change', () => { custom.hidden = choice.value !== 'custom'; });
    const saveSchedule = button(_('Сохранить интервал'), ui.createHandlerFn(null, async () => {
        const value = choice.value === 'custom' ? minutes.value : choice.value;
        message.textContent = '';
        if (value !== '0' && !valid(value)) {
            showError(_('Введите целое число минут от 5 до 1440.'));
            return;
        }
        try {
            uci.set(settings, 'ui', 'subscription_refresh_minutes', value);
            await save();
            message.textContent = _('Интервал сохранён.');
        }
        catch (error) { showError(error.message); }
    }), true);
    const checkNow = button(_('Проверить сейчас'), ui.createHandlerFn(null, async () => {
        message.textContent = '';
        if (await action('subscription_refresh'))
            message.textContent = _('Проверка подписки поставлена в очередь.');
    }));
    return E('section', { class: 'rw-subscription-schedule' }, [
        E('strong', {}, [label]),
        E('div', { class: 'rw-control-description' }, [_('Для текущей HTTPS-подписки sing-box или Xray. По умолчанию — раз в час.')]),
        E('div', { class: 'rw-actions rw-aligned-controls' }, [choice, custom, saveSchedule, checkNow]),
        message
    ]);
}

const componentNames = {
    xray: _('Xray · VLESS / WebSocket'),
    singbox: _('sing-box · включая Outline'),
    openvpn: _('OpenVPN'),
    amneziawg: _('AmneziaWG'),
    wireguard: _('WireGuard')
};
const componentBlockers = {
    profile: _('Используется сохранённым профилем'),
    running: _('Используется работающим или приостановленным туннелем'),
    network: _('Используется сетевой конфигурацией OpenWrt'),
    'built-in': _('Входит в прошивку')
};

async function installedComponentGroups() {
    const { groups } = await listComponents();
    if (!Array.isArray(groups)) throw new Error('Invalid component inventory');
    return groups;
}

async function componentsDialog(action) {
    let groups;
    try {
        groups = await installedComponentGroups();
    } catch {
        ui.addNotification(null, E('p', {}, [jobErrors['components-read']]));
        return;
    }
    const list = E('div', { class: 'rw-component-list' });
    const message = E('p', { role: 'status' });
    const error = E('p', { role: 'alert', class: 'rw-install-error' });
    const close = button(_('Закрыть'), () => ui.hideModal());
    let fields = [];
    const selectAll = E('input', { type: 'checkbox' });
    const selectAllLabel = E('label', { class: 'rw-component-option' }, [
        selectAll, E('strong', {}, [_('Выбрать все доступные')])
    ]);
    const choices = () => fields.filter(({ group }) => !group.blocker);
    selectAll.addEventListener('change', () => {
        for (const { field } of choices()) field.checked = selectAll.checked;
        updateChoice();
    });
    const remove = button(_('Удалить выбранное'), ui.createHandlerFn(null, async () => {
        const selected = fields.filter(({ field }) => field.checked).map(({ group }) => group);
        if (!selected.length) return;
        const names = selected.map(group => componentNames[group.id]).join(', ');
        if (!window.confirm(_('Удалить установленные пакеты: %s?').format(names))) return;
        close.disabled = true;
        selectAll.disabled = true;
        remove.disabled = true;
        error.textContent = '';
        message.textContent = _('Проверка и удаление пакетов…');
        fields.forEach(({ field }) => { field.disabled = true; });
        try {
            const ok = await action('remove_components', selected.map(group => group.id).join(','), false, {
                update: state => {
                    if (state.phase === 'remove') message.textContent = _('Удаление пакетов…');
                },
                fail: text => { error.textContent = text; }
            });
            if (ok) {
                ui.hideModal();
                ui.addNotification(null, E('p', {}, [_('Выбранные пакеты удалены.')]), 'info');
            } else {
                renderGroups(await installedComponentGroups());
            }
        } catch {
            renderGroups([]);
            list.replaceChildren();
            error.textContent = jobErrors['components-read'];
        } finally {
            close.disabled = false;
            message.textContent = '';
        }
    }), 'danger');
    function updateChoice() {
        const available = choices();
        const count = available.filter(({ field }) => field.checked).length;
        selectAll.checked = available.length > 0 && count === available.length;
        selectAll.indeterminate = count > 0 && count < available.length;
        selectAll.disabled = available.length === 0;
        selectAllLabel.hidden = available.length === 0;
        remove.disabled = count === 0;
    }
    function renderGroups(rows) {
        fields = rows.map(group => {
            const field = E('input', { type: 'checkbox', disabled: group.blocker ? true : null });
            field.addEventListener('change', updateChoice);
            return { group, field };
        });
        list.replaceChildren(...fields.map(({ group, field }) => {
            const detail = componentBlockers[group.blocker] ||
                (group.removable.length < group.packages.length ? _('Для удаления: %s').format(group.removable.join(', ')) : '');
            return E('label', { class: 'rw-component-option' }, [
                field, E('span', {}, [
                    E('strong', {}, [componentNames[group.id]]),
                    E('small', {}, [group.packages.join(', ')]),
                    ...(detail ? [E('small', {}, [detail])] : [])
                ])
            ]);
        }));
        if (!rows.length) list.appendChild(E('p', {}, [_('Компоненты туннелей не установлены.')]));
        updateChoice();
    }
    renderGroups(groups);
    ui.showModal(_('Компоненты туннелей'), [
        E('p', {}, [_('Отметьте ненужные компоненты. Под каждым указаны установленные пакеты.')]),
        selectAllLabel, list, message, error,
        E('div', { class: 'rw-actions rw-activate-actions' }, [remove, close])
    ], 'rw-activate-modal');
}

const serviceCategories = [
    ['youtube', 'YouTube'], ['telegram', 'Telegram'], ['meta', 'Meta / WhatsApp'],
    ['ai', _('Искусственный интеллект')], ['discord', 'Discord'], ['4pda', '4PDA']
];
const readDiagnostics = rpc.declare({ object: 'routewolf_ui', method: 'diagnostics', reject: true });

function diagnosticsPanel(action) {
    const output = E('div', { class: 'rw-diagnostic-output' });
    let report = null;
    const download = button(_('Скачать отчёт'), () => {
        if (!report) return;
        const url = URL.createObjectURL(new Blob([JSON.stringify(report, null, 2)], { type: 'application/json' }));
        const link = E('a', { href: url, download: 'routewolf-diagnostic.json' });
        link.click();
        setTimeout(() => URL.revokeObjectURL(url), 1000);
    });
    download.disabled = true;
    const load = async () => {
        try {
            report = await readDiagnostics();
            const resources = report.resources || {};
            const net = report.connectivity || {};
            const tunnel = report.tunnel || {};
            const routes = report.service_routes || {};
            const probeStatus = value => ({ ok: _('работает'), failed: _('нет ответа'),
                no_route: _('маршрута нет'), not_tested: _('не проверено') })[value] || _('не проверено');
            output.replaceChildren(
                E('p', {}, [_('Канал: %s · Доступно ОЗУ: %s МиБ').format(report.channel || '?', ((resources.available_kib || 0) / 1024).toFixed(1))]),
                E('p', {}, [_('WAN: %s · Служба DNS: %s · Интерфейс VPN: %s').format(
                    net.wan_default ? _('маршрут есть') : _('маршрута нет'),
                    net.dns_running ? _('запущена') : _('не запущена'),
                    tunnel.link_up ? _('поднят') : _('не поднят'))]),
                E('p', {}, [_('Интерфейсы выхода: IPv4 — %s · IPv6 — %s').format(
                    (net.ipv4_devices || []).join(', ') || '—', (net.ipv6_devices || []).join(', ') || '—')]),
                ...(net.provider_checks || []).map(row => E('p', {}, [
                    [row.interface, row.protocol, row.device, 'IPv' + row.family,
                        row.selected ? _('выбран OpenWrt') : '',
                        row.result === 'failed' ? _('нет ответа') : _('есть ответ по %s').format(row.result.toUpperCase()),
                        _('%d с назад').format(row.age)].filter(Boolean).join(' · ')
                ])),
                E('p', {}, [_('DNS-запрос: %s · HTTPS IPv4: %s · HTTPS IPv6: %s').format(
                    probeStatus(net.dns_probe), probeStatus(net.https_ipv4), probeStatus(net.https_ipv6))]),
                E('p', { class: 'rw-list-hint' }, [_('Проверка HTTPS обращается к openwrt.org через первый интерфейс каждого типа. UDP и скорость видео не проверяются.')]),
                E('p', {}, [_('Сервисные маршруты: %s').format(routes.policy_loaded ? _('загружены') : _('не загружены'))]),
                E('table', { class: 'table' }, [
                    E('tr', {}, [_('Категория'), _('Доменов / IPv4'), _('Использование'), _('Дата библиотеки')].map(t => E('th', {}, [t]))),
                    ...(report.categories || []).map(row => E('tr', {}, [
                        E('td', {}, [(serviceCategories.find(c => c[0] === row.id) || [null, row.id])[1]]),
                        E('td', {}, [String(row.domains || 0) + ' / ' + String(row.ipv4 || 0)]),
                        E('td', {}, [row.explicit_rule && routes.enabled ? _('Отдельное правило') : row.library_selected ? _('Общая библиотека') : _('Не выбрано')]),
                        E('td', {}, [row.domains_updated ? new Date(row.domains_updated * 1000).toLocaleString() : _('Нет данных')])
                    ]))
                ])
            );
            download.disabled = false;
        } catch (error) {
            output.replaceChildren(E('p', {}, [error.message]));
        }
    };
    return { panel: E('div', {}, [
        E('h3', {}, [_('Диагностика и использование списков')]),
        E('div', { class: 'rw-actions rw-diagnostic-actions' }, [button(_('Проверить интернет'), ui.createHandlerFn(null, async () => {
            if (await action('scan_wan')) await load();
        })), button(_('Обновить снимок'), ui.createHandlerFn(null, load)), download]), output
    ]), open: load };
}

function serviceRoutesPanel(save, action) {
    const enabled = E('input', { type: 'checkbox', checked: uci.get(settings, 'ui', 'services_enabled') === '1' || null });
    const rows = [];
    const targets = [ ['main', _('По общим правилам RouteWolf')], ['wan', _('Напрямую через WAN')], ['pool', _('Отдельный профиль / пул AWG или WG')] ];
    const profiles = uci.sections(settings, 'profile').filter(p => ['amneziawg', 'wireguard'].includes(p.protocol) && p.disabled !== '1' && !p.existing_ref);
    const body = E('div', { class: 'rw-service-categories' });
    for (const [category, label] of serviceCategories) {
        const existing = uci.sections(settings, 'service').find(row => row.category === category);
        const active = E('input', { type: 'checkbox', checked: existing && existing.enabled === '1' || null });
        const target = E('select', {}, targets.map(([id, name]) => E('option', { value: id, selected: existing && existing.target === id || null }, [name])));
        const selected = existing ? L.toArray(existing.profiles) : [];
        const choices = E('div', { class: 'rw-service-pool' }, profiles.map(profile => {
            const check = E('input', { type: 'checkbox', 'data-profile': profile['.name'], checked: selected.includes(profile['.name']) || null });
            return E('label', {}, [check, ' ' + (profile.name || profile['.name'])]);
        }));
        const refresh = () => { choices.hidden = target.value !== 'pool'; };
        target.addEventListener('change', refresh);
        refresh();
        body.append(E('div', { class: 'rw-service-category' }, [E('label', {}, [active, ' ' + label]), target, choices]));
        rows.push({ category, existing, active, target, choices });
    }
    return E('div', {}, [
        E('h3', {}, [_('Маршруты по сервисам — тестовый режим')]),
        E('label', {}, [enabled, ' ' + _('Включить сервисные маршруты')]),
        E('p', { class: 'rw-list-hint' }, [_('Отдельные выходы и пулы пока доступны для AmneziaWG и WireGuard, только IPv4. Нужны отдельные клиентские ключи. Для OpenVPN, Outline и подписок можно выбрать основной профиль. Используются категории из текущей библиотеки; после её обновления примените правила снова.')]),
        body,
        E('p', { class: 'rw-list-hint' }, [_('Пул сохраняет работающий сервер, а при сбое выбирает доступный. Он не измеряет скорость видео. Если все серверы недоступны, блокируется только соответствующая категория; обычный WAN сохраняется. Классификация доменов требует DNS через роутер.')]),
        button(_('Сохранить и применить сервисные маршруты'), ui.createHandlerFn(null, async () => {
            for (const row of rows) {
                const selected = Array.from(row.choices.querySelectorAll('input:checked')).map(e => e.dataset.profile);
                if (enabled.checked && row.active.checked && row.target.value === 'pool' && (!selected.length || selected.length > 3))
                    throw new Error(_('Выберите от одного до трёх профилей в пуле.'));
                const id = row.existing ? row.existing['.name'] : uci.add(settings, 'service');
                row.existing = { '.name': id };
                uci.set(settings, id, 'category', row.category);
                uci.set(settings, id, 'enabled', row.active.checked ? '1' : '0');
                uci.set(settings, id, 'target', row.target.value);
                uci.set(settings, id, 'profiles', selected);
            }
            uci.set(settings, 'ui', 'services_enabled', enabled.checked ? '1' : '0');
            await save();
            return action('services_apply');
        }), true)
    ]);
}

function servicePanel(result, action, showError, save) {
    const setting = change => async value => {
        if (!await change(value))
            throw new Error(_('RouteWolf не подтвердил изменение. Для старой установки проверьте обновление с параметром --luci по SSH.'));
        return true;
    };
    const items = [
        actionRow(_('Списки при загрузке'), _('Запускает загрузку списков после включения роутера.'), setting(startup), result.lists_boot, showError),
        result.channel === 'testing' ? E('div', { class: 'rw-control' }, [E('div', {}, [
            E('strong', {}, [_('Автообновление кода')]),
            E('small', { class: 'rw-control-description' }, [_('Beta обновляется вручную кнопкой «Обновить проект».')])
        ])]) : actionRow(_('Автообновление кода'), _('Проверка одобренных исправлений в 03:00 по времени роутера.'),
            setting(codeUpdates), result.code_auto, showError),
        actionRow(_('Перехват DNS'), _('Перенаправляет обычный DNS устройств LAN через dnsmasq роутера.'),
            value => action(value === 'enable' ? 'dns_on' : 'dns_off'), result.dns_force, showError)
    ];
    const commands = [
        [_('Обновить проект'), 'update'],
        [_('Перезапустить RouteWolf'), 'reload_project'],
        [_('Проверить правила'), 'check']
    ];
    if (result.tunnel && !result.paused) {
        commands.push([_('Проверить VPN'), 'probe_vpn'], [_('Восстановить маршруты'), 'repair'], [_('Перезапустить туннель'), 'restart']);
    }
    if (result.protocol === 'openvpn')
        commands.push([_('Включить DCO'), 'dco_on'], [_('Выключить DCO'), 'dco_off']);
    return E('div', { class: 'rw-service-panel' }, [
        ...items,
        subscriptionSchedule(action, save, showError),
        E('h3', { class: 'rw-service-heading' }, [_('Действия')]),
        E('div', { class: 'rw-actions rw-service-actions' }, [...commands.map(([label, cmd]) => button(label, ui.createHandlerFn(null, () => {
            if ((cmd === 'restart' || cmd === 'reload_project') &&
                !window.confirm(cmd === 'restart' ? _('Перезапустить действующий туннель?') : _('Перезапустить маршрутизацию RouteWolf?')))
                return;
            return action(cmd);
        }), cmd === 'dco_on' ? 'enable' : cmd === 'dco_off' ? 'disable' : null)), button(_('Удалить компоненты'), ui.createHandlerFn(null, () => componentsDialog(action)), 'danger')])
    ]);
}

function libraryDialog(addEntries) {
    const groups = E('select', { 'aria-label': _('Группа сервисов') },
        libraryGroups.map(([id, label]) => E('option', { value: id }, [label])));
    const kinds = E('select', { 'aria-label': _('Тип записей') },
        [['all', _('Домены и IP')], ...localLists].map(([id, label]) => E('option', { value: id }, [label])));
    const search = E('input', { type: 'search', maxlength: 80, placeholder: _('Найти домен или IP'), 'aria-label': _('Поиск по библиотеке') });
    const results = E('div', { class: 'rw-library-results' });
    const metadata = E('span', { role: 'status' });
    const errorMessage = E('span', { class: 'rw-library-error', role: 'alert' });
    const choose = E('input', { type: 'checkbox' });
    const selected = new Map();
    let offset = 0, generation = 0, total = 0, updated = 0, revision = '';
    let entries = [], loading = true;
    const chooseAll = E('input', { type: 'checkbox' });
    const previous = button(_('Назад'), () => { offset -= pageSize; fetchPage(); });
    const next = button(_('Дальше'), () => { offset += pageSize; fetchPage(); });
    const copy = button(_('Добавить в свои'), () => applySelection(false, false), true);
    const copyAll = button(_('Добавить все'), () => applySelection(false, true));
    const exclude = button(_('Исключить'), () => applySelection(true, false));
    const close = button(_('Закрыть'), () => { ++generation; ui.hideModal(); });

    function id(entry) { return entry.kind + ':' + entry.value; }
    function metadataText() {
        const count = chooseAll.checked ? total : selected.size;
        const text = total ? (offset + 1) + '–' + Math.min(offset + pageSize, total) + ' / ' + total : _('Совпадений нет');
        metadata.textContent = text + (count ? ' · ' + _('Выбрано') + ' ' + count : '') +
            (updated ? ' · ' + new Date(updated * 1000).toLocaleDateString() : '');
    }
    function updateControls() {
        const visibleSelected = entries.filter(({ entry }) => chooseAll.checked || selected.has(id(entry))).length;
        choose.checked = !!entries.length && visibleSelected === entries.length;
        choose.indeterminate = visibleSelected > 0 && visibleSelected < entries.length;
        choose.disabled = loading || !entries.length;
        chooseAll.disabled = loading || !total;
        copy.disabled = exclude.disabled = loading || !(chooseAll.checked ? total : selected.size);
        copyAll.disabled = loading || !total;
        previous.disabled = loading || offset === 0;
        next.disabled = loading || offset + pageSize >= total;
        metadataText();
    }
    function syncCheckboxes() {
        entries.forEach(({ entry, field }) => { field.checked = chooseAll.checked || selected.has(id(entry)); });
    }
    function filter() {
        return [kinds.value, search.value.trim(), groups.value];
    }
    async function applySelection(excluded, all) {
        errorMessage.textContent = '';
        const current = generation;
        const scope = filter();
        const expected = revision;
        let values = [...selected.values()];
        if (all || chooseAll.checked) {
            try {
                loading = true;
                updateControls();
                values = [];
                for (let start = 0; start < total;) {
                    const page = await libraryPage(scope[0], scope[1], String(start), scope[2], String(bulkPageSize));
                    if (current !== generation)
                        return;
                    if (page.revision !== expected || page.total !== total || !page.entries?.length)
                        throw new Error(_('Список изменился. Обновите результаты поиска.'));
                    values.push(...page.entries);
                    const bytes = {};
                    for (const entry of values) {
                        bytes[entry.kind] = (bytes[entry.kind] || 0) + entry.value.length + 1;
                        if (bytes[entry.kind] > maxListBytes)
                            throw new Error(_('Слишком много записей. Уточните группу или поиск.'));
                    }
                    start += page.entries.length;
                }
            }
            catch (error) {
                if (current === generation)
                    errorMessage.textContent = error.message;
                return;
            }
            finally {
                if (current === generation) {
                    loading = false;
                    updateControls();
                }
            }
        }
        if (!values.length)
            return;
        try {
            addEntries(values, excluded);
            close.click();
        } catch (error) {
            errorMessage.textContent = error.message;
        }
    }
    async function fetchPage() {
        const current = ++generation;
        const scope = filter();
        loading = true;
        entries = [];
        updateControls();
        results.replaceChildren();
        errorMessage.textContent = '';
        try {
            const page = await libraryPage(scope[0], scope[1], String(offset), scope[2], String(pageSize));
            if (current !== generation)
                return;
            total = page.total;
            updated = page.updated;
            revision = page.revision;
            entries = (page.entries || []).map(entry => {
                const field = E('input', { type: 'checkbox' });
                field.addEventListener('change', () => {
                    if (chooseAll.checked) {
                        chooseAll.checked = false;
                        entries.forEach(item => { if (item.field.checked) selected.set(id(item.entry), item.entry); });
                    }
                    if (field.checked) selected.set(id(entry), entry); else selected.delete(id(entry));
                    updateControls();
                });
                return { entry, field };
            });
            results.replaceChildren(...entries.map(({ entry, field }) => E('label', {}, [
                field, entry.value, scope[0] === 'all' ? E('small', {}, [entry.kind === 'domains' ? _('домен') : entry.kind === 'ipv4' ? 'IPv4' : 'IPv6']) : ''
            ])));
            syncCheckboxes();
        }
        catch (error) {
            if (current === generation)
                errorMessage.textContent = _('Не удалось прочитать локальную копию библиотеки.');
        }
        finally {
            if (current === generation) {
                loading = false;
                updateControls();
            }
        }
    }
    const startSearch = () => {
        offset = total = 0;
        chooseAll.checked = false;
        selected.clear();
        return fetchPage();
    };
    kinds.value = 'domains';
    groups.addEventListener('change', () => {
        kinds.value = groups.value === 'all' ? 'domains' : 'all';
        search.value = '';
        startSearch();
    });
    kinds.addEventListener('change', startSearch);
    search.addEventListener('keydown', event => {
        if (event.key === 'Enter') {
            event.preventDefault();
            startSearch();
        }
    });
    search.addEventListener('input', () => {
        ++generation;
        loading = true;
        updateControls();
    });
    choose.addEventListener('change', () => {
        chooseAll.checked = false;
        entries.forEach(({ entry }) => {
            if (choose.checked) selected.set(id(entry), entry); else selected.delete(id(entry));
        });
        syncCheckboxes();
        updateControls();
    });
    chooseAll.addEventListener('change', () => {
        if (chooseAll.checked) selected.clear();
        syncCheckboxes();
        updateControls();
    });
    ui.showModal(_('Библиотека RouteWolf'), [
        E('div', { class: 'rw-library' }, [
            E('div', { class: 'rw-library-filter' }, [groups, kinds, search, button(_('Найти'), startSearch)]),
            E('div', { class: 'rw-library-meta' }, [
                E('div', { class: 'rw-library-selection' }, [
                    E('label', {}, [choose, _('Выбрать страницу')]), E('label', {}, [chooseAll, _('Выбрать все')])
                ]),
                metadata
            ]),
            results, errorMessage,
            E('div', { class: 'rw-library-footer' }, [previous, next, copy, copyAll, exclude, close])
        ])
    ], 'rw-library-modal');
    fetchPage();
}

function geoDialog(addEntries, ipv6Enabled) {
    const types = { geosite: 'GeoSite', geoip: 'GeoIP' };
    const limit = 8;
    const selected = new Map();
    const kind = E('select', { 'aria-label': _('Тип геоданных') }, [
        E('option', { value: 'all' }, [_('Домены и IP')]),
        E('option', { value: 'geosite' }, ['GeoSite · ', _('домены')]),
        E('option', { value: 'geoip' }, ['GeoIP · ', _('адреса')])
    ]);
    const search = E('input', {
        type: 'search', maxlength: 72, placeholder: _('Поиск, например YouTube или Telegram'),
        'aria-label': _('Поиск категорий')
    });
    const results = E('div', { class: 'rw-geo-results', 'aria-label': _('Категории') });
    const selectionCount = E('strong', { role: 'status' });
    const selectionItems = E('ul', { 'aria-label': _('Выбранные категории') });
    const summary = E('div', { class: 'rw-geo-selected', hidden: true }, [selectionCount, selectionItems]);
    const notice = E('p', { class: 'rw-list-hint', role: 'status' });
    const error = E('p', { class: 'rw-install-error', role: 'alert' });
    const close = button(_('Закрыть'), () => ui.hideModal());
    let running = false;

    function updateSelection() {
        copy.disabled = running || !selected.size;
        summary.hidden = !selected.size;
        const count = _('Выбрано категорий: %d').format(selected.size);
        if (selectionCount.textContent !== count)
            selectionCount.textContent = count;
        selectionItems.replaceChildren(...Array.from(selected.values(), match =>
            E('li', {}, [E('span', {}, [types[match.type]]), match.name])));
        results.querySelectorAll('input').forEach(box => {
            box.disabled = running || (!box.checked && selected.size >= limit);
        });
    }
    function renderResults() {
        const query = search.value.trim().toLowerCase();
        const filter = /^(geosite|geoip):(.*)$/.exec(query);
        const term = filter ? filter[2].trim() : query;
        const matches = Object.keys(types)
            .filter(type => filter ? filter[1] === type : kind.value === 'all' || kind.value === type)
            .flatMap(type => geoCatalog.categories[type].filter(name => name.includes(term))
                .map(name => ({ type, name, key: type + ':' + name })));
        matches.sort((a, b) => Number(b.name === term) - Number(a.name === term) ||
            Number(b.name.startsWith(term)) - Number(a.name.startsWith(term)) ||
            a.name.localeCompare(b.name));
        results.replaceChildren(...matches.slice(0, 40).map(match => {
            const box = E('input', { type: 'checkbox', checked: selected.has(match.key) || null });
            box.addEventListener('change', () => {
                if (box.checked) selected.set(match.key, match);
                else selected.delete(match.key);
                error.textContent = '';
                updateSelection();
            });
            return E('label', {}, [box, E('span', {}, [match.name]), E('small', {}, [types[match.type]])]);
        }));
        if (!matches.length)
            results.appendChild(E('p', {}, [_('Категории не найдены.')]));
        if (matches.length > 40)
            results.appendChild(E('p', {}, [_('Показаны первые 40 категорий. Уточните поиск.')]));
        results.scrollTop = 0;
        updateSelection();
    }
    const copy = button(_('Добавить в список'), async () => {
        if (running || !selected.size) return;
        running = kind.disabled = search.disabled = close.disabled = true;
        error.textContent = '';
        updateSelection();
        const requested = [...selected.values()];
        const entries = [];
        const failures = [];
        const imported = [];
        let skipped = false;
        try {
            for (const match of requested) {
                if (!search.isConnected) return;
                notice.textContent = _('Загрузка %s…').format(match.key);
                try {
                    const reply = await geoData(match.type, match.name);
                    if (reply.too_large)
                        throw new Error(_('категория превышает лимит 24 КБ'));
                    const usable = reply.entries.filter(item => ipv6Enabled || item.kind !== 'ipv6');
                    if (!usable.length)
                        throw new Error(_('нет подходящих записей'));
                    entries.push(...usable);
                    imported.push(match.key);
                    skipped ||= reply.skipped > 0 || usable.length !== reply.entries.length;
                } catch (failure) {
                    failures.push(match.key + ' — ' + (failure.message || _('не удалось загрузить')));
                }
            }
            if (!search.isConnected) return;
            if (entries.length)
                addEntries(entries, false);
            imported.forEach(key => selected.delete(key));
            if (!failures.length && !skipped) {
                ui.hideModal();
                return;
            }
            if (skipped)
                failures.push(_('Поддерживаемые записи добавлены. Сложные правила и отключённый IPv6 пропущены.'));
            error.textContent = failures.join('\n');
        } catch (failure) {
            error.textContent = failure.message;
        } finally {
            running = kind.disabled = search.disabled = close.disabled = false;
            notice.textContent = '';
            renderResults();
        }
    }, true);
    search.addEventListener('input', renderResults);
    kind.addEventListener('change', renderResults);
    ui.showModal(_('Импорт GeoIP и GeoSite'), [
        E('div', { class: 'rw-geo-fields' }, [kind, search]), results,
        E('p', { class: 'rw-list-hint' }, [_('До восьми категорий за раз. Записи появятся в своих списках. Затем нажмите «Применить списки».')]),
        summary, notice, error,
        E('div', { class: 'rw-geo-actions' }, [copy, close])
    ], 'rw-geo-modal');
    renderResults();
}

function listAddress(kind, address) {
    if (kind === 'ipv4') {
        const octets = address.split('.');
        if (octets.length !== 4 || octets.some(octet => !/^(0|[1-9][0-9]{0,2})$/.test(octet) || Number(octet) > 255))
            return null;
        return { address, value: octets.reduce((value, octet) => (value << 8n) | BigInt(octet), 0n) };
    }
    if (!/^[\da-f:.]+$/i.test(address))
        return null;
    try {
        const canonical = new URL('http://[' + address + ']/').hostname.slice(1, -1);
        const pieces = canonical.split('::');
        const left = pieces[0] ? pieces[0].split(':') : [];
        const right = pieces[1] ? pieces[1].split(':') : [];
        const words = pieces.length === 1 ? left : [...left, ...Array(8 - left.length - right.length).fill('0'), ...right];
        return { address: canonical, value: BigInt('0x' + words.map(word => word.padStart(4, '0')).join('')) };
    } catch (error) {
        return null;
    }
}

function cleanList(kind, draft, excluded) {
    const retained = [];
    const removed = [];
    const records = [];
    const bits = kind === 'ipv4' ? 32 : 128;
    const minimum = excluded ? 1 : kind === 'ipv4' ? 16 : 32;
    const seen = new Set();
    for (const line of draft.split(/\r?\n/)) {
        const [entry, comment] = line.split(/#(.*)/);
        if (!entry.trim()) {
            if (comment != null)
                retained.push({ text: line });
            continue;
        }
        // Keep the same line-oriented format as the setting and validator.
        const original = entry.trim();
        if (kind === 'domains') {
            const name = original.toLowerCase().replace(/\.$/, '');
            const labels = name.split('.');
            if (name.length > 253 || labels.length < 2 || !/[a-z]/.test(labels[labels.length - 1]) ||
                labels.some(label => !/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(label))) {
                removed.push([original, _('недопустимое доменное имя')]);
                continue;
            }
            if (seen.has(name)) {
                removed.push([original, _('дубликат')]);
                continue;
            }
            seen.add(name);
            retained.push({ text: line });
            continue;
        }
        const parts = original.split('/');
        const parsed = listAddress(kind, parts[0]);
        const prefix = parts.length === 1 ? bits : Number(parts[1]);
        if (!parsed || parts.length > 2 || (parts.length === 2 && !/^(0|[1-9][0-9]{0,2})$/.test(parts[1])) || prefix > bits) {
            removed.push([original, _('неверный IP-адрес или префикс')]);
            continue;
        }
        if (prefix < minimum) {
            removed.push([original, _('слишком широкая сеть, минимальный префикс /%d').format(minimum)]);
            continue;
        }
        const width = 1n << BigInt(bits - prefix);
        if (parsed.value % width !== 0n) {
            removed.push([original, _('адрес содержит биты узла для указанного префикса')]);
            continue;
        }
        const top = parsed.value >> BigInt(bits - (kind === 'ipv4' ? 8 : 16));
        const reserved = kind === 'ipv4'
            ? top === 0n || top === 127n || top >= 224n || (parsed.value >> 16n) === 0xa9fen
            : top >= 0xff00n || (top >= 0xfe80n && top <= 0xfebfn) || parsed.value <= 1n;
        if (reserved) {
            removed.push([original, _('служебный или локальный диапазон')]);
            continue;
        }
        const record = { original, text: line, first: parsed.value, last: parsed.value + width - 1n };
        records.push(record);
        retained.push(record);
    }
    records.sort((a, b) => a.first !== b.first ? (a.first < b.first ? -1 : 1) : (a.last > b.last ? -1 : a.last < b.last ? 1 : 0));
    let covering = null;
    for (const record of records) {
        if (covering && record.last <= covering.last) {
            record.omit = true;
            const reason = record.first === covering.first && record.last === covering.last
                ? _('дубликат записи %s') : _('уже входит в подсеть %s');
            removed.push([record.original, reason.format(covering.original)]);
        } else {
            covering = record;
        }
    }
    return { value: retained.filter(record => !record.omit).map(record => record.text).join('\n'), removed };
}

function listPanel(result, save, action) {
    const useProject = E('input', { type: 'checkbox', checked: uci.get(settings, 'ui', 'project_lists') !== '0' || null });
    const drafts = {};
    const fields = {};
    const previews = {};
    for (const [key] of localLists) {
        drafts[key] = uci.get(settings, 'ui', key) || '';
        drafts['exclude_' + key] = uci.get(settings, 'ui', 'exclude_' + key) || '';
    }
    const sourceMode = E('select', { 'aria-label': _('Источник списков') }, [
        E('option', { value: 'default' }, [_('Списки по умолчанию')]),
        E('option', { value: 'local' }, [_('Свои записи')])
    ]);
    let editing = 'default';
    let libraryDrafts = null;
    let applying = false;
    let opened = false;
    let previewGeneration = 0;
    const changes = {};
    const checkStatus = E('p', { class: 'rw-list-hint', 'aria-live': 'polite' });
    function readFields() {
        if (editing === 'local')
            localLists.forEach(([key]) => { drafts[key] = fields[key].value; });
    }
    function listRows(key, value) {
        return new Map(value.split(/\r?\n/).filter(line => line.trim()).map(line => {
            const entry = line.split('#', 1)[0].trim();
            const id = key === 'domains' ? entry.toLowerCase().replace(/\.$/, '') : entry.toLowerCase();
            return [id || line.trim(), line];
        }));
    }
    function readLibraryPage(key) {
        const preview = previews[key];
        if (!libraryDrafts || !preview.rows)
            return;
        const excludedKey = 'exclude_' + key;
        const rows = listRows(key, fields[key].value);
        const own = listRows(key, libraryDrafts[key]);
        const excluded = listRows(key, libraryDrafts[excludedKey]);
        for (const [id, line] of preview.rows) {
            if (rows.has(id))
                continue;
            own.delete(id);
            if (line.split('#', 1)[0].trim())
                excluded.set(id, id);
        }
        for (const [id, line] of rows) {
            if (preview.rows.has(id) && !own.has(id))
                continue;
            own.set(id, line);
            if (!preview.rows.has(id))
                excluded.delete(id);
        }
        libraryDrafts[key] = Array.from(own.values()).join('\n');
        libraryDrafts[excludedKey] = Array.from(excluded.values()).join('\n');
        preview.rows = rows;
    }
    async function loadPreview(key, offset) {
        const generation = previewGeneration;
        const preview = previews[key];
        const { previous, next, status } = preview;
        readLibraryPage(key);
        preview.rows = null;
        previous.disabled = next.disabled = true;
        fields[key].readOnly = true;
        fields[key].value = '';
        status.textContent = _('Загрузка…');
        try {
            const page = await libraryPage(key, '', String(offset), 'all', String(bulkPageSize));
            if (generation !== previewGeneration)
                return;
            const entries = page.entries || [];
            if (!entries.length && offset > 0)
                return loadPreview(key, 0);
            const current = libraryDrafts || drafts;
            const own = listRows(key, current[key]);
            const excluded = listRows(key, current['exclude_' + key]);
            const rows = listRows(key, entries.map(entry => entry.value).join('\n'));
            for (const id of rows.keys())
                if (own.has(id) || excluded.has(id))
                    rows.delete(id);
            if (offset === 0)
                for (const [id, line] of own)
                    rows.set(id, line);
            preview.rows = rows;
            fields[key].value = Array.from(rows.values()).join('\n');
            fields[key].readOnly = !libraryDrafts || applying;
            fields[key].scrollTop = 0;
            status.textContent = page.total ? (offset + 1) + '–' + (offset + entries.length) + ' / ' + page.total :
                _('В библиотеке нет записей');
            preview.offset = offset;
            preview.retry = null;
            next.textContent = _('Дальше');
            previous.disabled = offset === 0;
            next.disabled = offset + bulkPageSize >= page.total;
        } catch (error) {
            if (generation !== previewGeneration)
                return;
            status.textContent = _('Не удалось прочитать библиотеку');
            preview.retry = offset;
            next.textContent = _('Повторить');
            previous.disabled = offset === 0;
            next.disabled = false;
        }
    }
    function showFields(mode, keepPage = false) {
        ++previewGeneration;
        editing = sourceMode.value = mode;
        const readOnly = mode === 'default';
        for (const [key, , placeholder] of localLists) {
            fields[key].readOnly = readOnly || applying;
            fields[key].placeholder = readOnly && !libraryDrafts ? '' : placeholder;
            if (libraryDrafts)
                fields[key].removeAttribute('maxlength');
            else
                fields[key].maxLength = maxListBytes;
            previews[key].navigation.hidden = !readOnly;
            previews[key].rows = null;
            if (readOnly) {
                loadPreview(key, keepPage ? previews[key].offset : 0);
            } else {
                fields[key].value = drafts[key];
            }
        }
    }
    function cleanDraft(key, field, value) {
        const cleaned = cleanList(key, value, field.startsWith('exclude_'));
        if (new TextEncoder().encode(cleaned.value).length > maxListBytes)
            throw new Error(_('Список превышает 24 КБ. Добавьте меньше записей.'));
        changes[field] = [...(changes[field] || []), ...cleaned.removed].slice(-200);
        return cleaned.value;
    }
    function refreshListStatus() {
        const count = Object.values(changes).reduce((total, records) => total + records.length, 0);
        checkStatus.textContent = count ? _('Исключено записей в текущем редакторе: %d.').format(count) : '';
    }
    async function applyLists(values) {
        const cleaned = {};
        for (const [key] of localLists) {
            cleaned[key] = cleanDraft(key, key, values[key]);
            const excluded = 'exclude_' + key;
            cleaned[excluded] = cleanDraft(key, excluded, values[excluded]);
        }
        refreshListStatus();
        uci.set(settings, 'ui', 'project_lists', useProject.checked ? '1' : '0');
        Object.entries(cleaned).forEach(([key, value]) => uci.set(settings, 'ui', key, value));
        await save();
        Object.assign(drafts, cleaned);
        libraryDrafts = null;
        const applied = await action('local_lists');
        showFields(editing, true);
        return applied;
    }
    async function showListReport() {
        const details = E('p', {}, [_('Загрузка отчёта библиотеки…')]);
        const rows = Object.entries(changes).flatMap(([field, records]) =>
            records.map(([entry, reason]) => [field, entry, reason]));
        ui.showModal(_('Проверка списков'), [
            E('h4', {}, [_('Свои записи и исключения')]),
            rows.length ? E('div', { class: 'rw-list-report' }, [E('ul', {}, rows.map(([field, entry, reason]) =>
                E('li', {}, [
                    field.startsWith('exclude_') ? _('Исключения') : _('Свои записи'),
                    ' · ', E('code', {}, [entry]), ' · ', reason
                ])))]) : E('p', {}, [_('В текущем редакторе пока нет отклонённых записей.')]),
            E('h4', {}, [_('Последняя проверка библиотеки RouteWolf')]),
            details,
            E('div', { class: 'rw-actions rw-activate-actions' }, [button(_('Закрыть'), () => ui.hideModal())])
        ], 'rw-activate-modal');
        try {
            const report = await listReport();
            if (report)
                details.replaceWith(E('pre', { class: 'rw-list-report' }, [report]));
            else
                details.textContent = _('Отчёт появится после обновления библиотеки.');
        } catch (error) {
            details.textContent = _('Не удалось открыть отчёт библиотеки.');
        }
    }
    function addEntries(entries, excluded) {
        readFields();
        const next = { ...drafts };
        for (const [key] of localLists) {
            const field = (excluded ? 'exclude_' : '') + key;
            const values = entries.filter(entry => entry.kind === key).map(entry => entry.value);
            next[field] = cleanDraft(key, field, [drafts[field], ...values].join('\n'));
        }
        Object.assign(drafts, next);
        showFields(excluded ? 'default' : 'local');
        refreshListStatus();
    }
    sourceMode.addEventListener('change', () => {
        readFields();
        showFields(sourceMode.value);
    });
    async function saveAndApply() {
        localLists.forEach(([key]) => readLibraryPage(key));
        readFields();
        applying = true;
        syncEditor();
        try {
            await applyLists(libraryDrafts || drafts);
        } finally {
            applying = false;
            syncEditor();
        }
    }
    const listEditor = button(_('Редактировать списки'), ui.createHandlerFn(null, () => {
        if (applying)
            return;
        if (libraryDrafts)
            return saveAndApply();
        readFields();
        libraryDrafts = { ...drafts };
        showFields('default', editing === 'default');
        syncEditor();
    }));
    const cancelEdit = button(_('Отмена'), () => {
        libraryDrafts = null;
        showFields('default', true);
        syncEditor();
    });
    const editorHint = E('p', { class: 'rw-list-hint', hidden: true }, [
        _('Удалите ненужные строки или добавьте свои, по одной записи на строку. Правки сохраняются при переходе между страницами.')
    ]);
    const browseLibrary = button(_('Загрузить из библиотеки'), () => libraryDialog(addEntries));
    const importGeo = button(_('Импорт GeoIP / GeoSite'), () => geoDialog(addEntries, result.ipv6_lists));
    const applyButton = button(_('Применить списки'), ui.createHandlerFn(null, saveAndApply), true);
    const updateLibrary = button(_('Обновить библиотеку'), ui.createHandlerFn(null, async () => {
        if (await action('lists') && editing === 'default' && !libraryDrafts)
            showFields('default');
    }));
    function syncEditor() {
        const active = !!libraryDrafts;
        listEditor.textContent = active ? _('Сохранить и применить') : _('Редактировать списки');
        listEditor.classList.toggle('cbi-button-positive', active);
        listEditor.classList.toggle('cbi-button-action', !active);
        listEditor.disabled = cancelEdit.disabled = applying;
        cancelEdit.hidden = editorHint.hidden = !active;
        for (const control of [sourceMode, useProject, browseLibrary, importGeo, applyButton, updateLibrary])
            control.disabled = applying || active;
        for (const [key] of localLists) {
            previews[key].navigation.inert = applying;
            fields[key].readOnly = applying || (editing === 'default' && (!active || !previews[key].rows));
        }
    }
    const cards = localLists.map(([key, label, placeholder]) => {
        const area = E('textarea', { rows: 6, maxlength: maxListBytes, placeholder, spellcheck: false });
        area.value = drafts[key];
        fields[key] = area;
        const previous = button(_('Назад'), () => loadPreview(key, Math.max(0, previews[key].offset - bulkPageSize)));
        const next = button(_('Дальше'), () => {
            const preview = previews[key];
            loadPreview(key, preview.retry ?? (preview.offset + bulkPageSize));
        });
        const status = E('span', { role: 'status' });
        const navigation = E('div', { class: 'rw-list-preview-nav', hidden: true }, [previous, status, next]);
        previews[key] = { previous, next, status, navigation, offset: 0, retry: null };
        return E('div', {}, [E('label', {}, [label, area]), navigation]);
    });
    const panel = E('div', {}, [
        E('div', { class: 'rw-list-sources' }, [
            E('label', { class: 'rw-list-checkbox' }, [useProject, _('Использовать списки проекта')]),
            browseLibrary,
            importGeo
        ]),
        result.lists_schedule_available ? actionRow(_('Ночное обновление в 02:00'),
            _('Обновляет библиотеку по времени роутера.'), listSchedule, result.lists_scheduled) : '',
        E('p', { class: 'rw-list-hint' }, [(result.backup_mode || result.mode) === 'inverse' ?
            _('Библиотека и свои списки задают прямой выход через WAN. Исключение убирает запись из библиотеки, а свои записи имеют приоритет.') :
            _('В выборочном режиме исключения отправляются через WAN. Если запись есть и в своих списках, она идёт через туннель. Обновление библиотеки сохраняет свои записи и исключения.')]),
        E('div', { class: 'rw-list-sources rw-aligned-controls' }, [sourceMode, listEditor, cancelEdit]),
        editorHint,
        E('div', { class: 'rw-list-grid' }, cards),
        checkStatus,
        E('div', { class: 'rw-list-grid rw-list-actions' }, [
            applyButton,
            updateLibrary,
            button(_('Почему записи пропущены?'), ui.createHandlerFn(null, showListReport))
        ])
    ]);
    syncEditor();
    return {
        panel,
        open() {
            if (opened) return;
            opened = true;
            showFields('default');
        }
    };
}

function awgSupportText(info) {
    const firmware = info.distribution || 'OpenWrt';
    const text = [firmware + (info.release ? ' ' + info.release : '') + '.'];
    if (info.custom_build)
        text.push(_('Нужна отдельная сборка AmneziaWG под ядро %s. Автоустановка из стандартного каталога недоступна.').format(info.kernel || '?'));
    if (info.installed)
        text.push(_('Установлен AmneziaWG %s. Поддерживаемые конфиги %s.').format(info.installed, info.installed_profiles));
    if (info.available && info.available !== info.installed)
        text.push(_('В каталоге сборок для этой OpenWrt доступен AWG %s, конфиги %s. Совместимость пакетов с ядром проверяется при установке.').format(info.available, info.available_profiles));
    if (!info.installed && !info.available)
        text.push(_('Поддержка версий AmneziaWG пока не определена. Требуется проверка пакетов для этой сборки.'));
    return text.join(' ');
}

function profileForm(openNodes, removeProfile, awgInfo, onProfileSaved, rowSwitch) {
    const map = new form.Map('routewolf_ui');
    const section = map.section(form.GridSection, 'profile', _('Профили туннелей'),
        _('Из панели можно активировать AmneziaWG, WireGuard, OpenVPN, sing-box, Xray (VLESS, Hysteria 2) и Outline.'));
    section.anonymous = true;
    section.addremove = true;
    section.addbtntitle = _('Добавить профиль');
    section.modaltitle = _('Профиль туннеля');
    const closeProfileModal = section.handleModalCancel;
    section.handleModalCancel = async function(modal, event, saved) {
        await closeProfileModal.call(this, modal, event, saved);
        if (saved) await onProfileSaved();
    };
    const editProfile = section.handleEdit;
    section.handleEdit = function(id, ...args) {
        if (!uci.get(settings, id, 'existing_ref'))
            return editProfile.call(this, id, ...args);
        const name = E('input', { type: 'text', maxlength: 64, value: uci.get(settings, id, 'name') || id });
        const routing = E('select', {}, ['routewolf', 'inverse', 'full'].map(key =>
            E('option', { value: key, selected: key === uci.get(settings, id, 'routing') || null }, [routeNames[key]])));
        ui.showModal(_('Профиль туннеля'), [
            E('label', {}, [_('Название'), name]),
            E('label', {}, [_('Маршрутизация'), routing]),
            E('div', { class: 'rw-actions' }, [
                button(_('Закрыть'), () => ui.hideModal()),
                button(_('Сохранить'), ui.createHandlerFn(this, async () => {
                    if (!name.value.trim()) return;
                    uci.set(settings, id, 'name', name.value.trim());
                    uci.set(settings, id, 'routing', routing.value);
                    await uci.save();
                    await commitProfiles(settings);
                    ui.hideModal();
                    await this.map.render();
                    await onProfileSaved();
                }), true)
            ])
        ]);
    };
    section.handleRemove = async function(id) {
        const name = uci.get(settings, id, 'name') || id;
        if (!window.confirm(_('Удалить профиль «%s»?').format(name))) return;
        await removeProfile(id);
    };
    const renderActions = section.renderRowActions;
    section.renderRowActions = function(id, ...args) {
        const cell = renderActions.call(this, id, ...args);
        const protocol = uci.get(settings, id, 'protocol');
        const source = uci.get(settings, id, 'source') || '';
        if ((protocol === 'vless' || protocol === 'singbox') && (source.startsWith('https://') || uci.get(settings, id, 'input_mode') === 'json')) {
            const actions = cell && cell.querySelector('div');
            if (actions) actions.firstElementChild.after(button(_('Серверы'), () => openNodes(id)));
        }
        const group = cell && cell.querySelector('div');
        if (group && protocol)
            group.prepend(rowSwitch(id));
        return cell;
    };

    let option = section.option(form.Value, 'name', _('Название'));
    option.rmempty = false;
    option.datatype = 'maxlength(64)';

    option = section.option(form.ListValue, 'protocol', _('Протокол'));
    option.rmempty = false;
    option.default = 'amneziawg';
    Object.keys(protocols).forEach(key => option.value(key, protocols[key]));
    option.textvalue = function(sectionId) {
        return protocols[this.cfgvalue(sectionId)] || '—';
    };

    option = section.option(form.ListValue, 'routing', _('Маршрутизация'));
    option.value('routewolf', routeNames.routewolf);
    option.value('inverse', routeNames.inverse);
    option.value('full', routeNames.full);
    option.value('json', routeNames.json);
    option.default = 'routewolf';
    option.rmempty = false;
    option.textvalue = function(sectionId) {
        return routeNames[this.cfgvalue(sectionId)] || '—';
    };
    option.validate = function(sectionId, value) {
        const protocol = this.section.getOption('protocol').formvalue(sectionId);
        return value !== 'json' || protocol === 'singbox' || _('Правила JSON доступны для подписки sing-box.');
    };

    option = section.option(form.ListValue, 'launch', _('Режим запуска'));
    option.value('boot', _('При загрузке'));
    option.value('manual', _('Вручную'));
    option.default = 'boot';
    option.rmempty = false;
    option.modalonly = true;

    option = section.option(form.DynamicList, 'dns', _('DNS профиля'),
        _('До четырёх IP-адресов. Для доменов через VPN используется DNS профиля, для прямых — системный. Если поле пустое или туннель недоступен, используется системный DNS.'));
    option.datatype = 'ipaddr';
    option.rmempty = true;
    option.modalonly = true;

    option = section.option(form.ListValue, 'input_mode', _('Способ добавления'));
    option.value('url', _('Ссылка или HTTPS-подписка'));
    option.value('json', _('Вставить JSON-конфигурацию'));
    option.default = 'url';
    option.modalonly = true;
    option.depends('protocol', 'vless');
    option.depends('protocol', 'singbox');

    option = section.option(form.Value, 'source', _('Ссылка на подписку или узел'));
    option.depends({ protocol: 'singbox', input_mode: 'url' });
    option.depends({ protocol: 'vless', input_mode: 'url' });
    option.depends('protocol', 'outline');
    option.password = true;
    option.rmempty = false;
    option.modalonly = true;
    option.validate = function(sectionId, value) {
        const protocol = this.section.getOption('protocol').formvalue(sectionId);
        if (protocol === 'outline')
            return (/^ss:\/\/\S+$/.test(value) && value.length <= 8192) || _('Введите ссылку ss://.');
        if (protocol === 'vless' && value.startsWith('vless://')) {
            try {
                const link = new URL(value);
                const transport = link.searchParams.get('type') || 'raw';
                if (link.searchParams.get('security') === 'reality' && !['tcp', 'raw', 'xhttp', 'splithttp', 'grpc'].includes(transport))
                    return _('REALITY поддерживается с TCP/RAW, XHTTP и gRPC. Для WebSocket используйте TLS.');
            } catch (error) { return _('Проверьте ссылку VLESS.'); }
        }
        if (protocol === 'vless')
            return (/^(vless|hy2|hysteria2|https):\/\/\S+$/.test(value) && value.length <= 8192) ||
                _('Введите vless://, hy2://, hysteria2:// или HTTPS-подписку.');
        return (/^(https|vless|trojan|hysteria2|hy2):\/\/\S+$/.test(value) && value.length <= 8192) ||
            _('Введите HTTPS-ссылку подписки или ссылку на узел.');
    };

    option = section.option(form.DummyValue, '_awg_support', _('Поддержка AmneziaWG'));
    option.modalonly = true;
    option.depends('protocol', 'amneziawg');
    option.renderWidget = () => {
        const parts = [E('span', {}, [(awgInfo.distribution || 'OpenWrt') + ' ' + (awgInfo.release || '—')])];
        if (awgInfo.custom_build)
            parts.push(E('span', { class: 'rw-awg-build-note' }, [_('Нужна сборка AWG под ядро %s').format(awgInfo.kernel || '?')]));
        if (awgInfo.installed) {
            parts.push(E('span', {}, ['AWG ' + awgInfo.installed]));
            parts.push(E('span', {}, [_('Конфиги: %s').format(awgInfo.installed_profiles)]));
        }
        if (awgInfo.available && awgInfo.available !== awgInfo.installed) {
            parts.push(E('span', {}, [_('В каталоге: AWG %s').format(awgInfo.available)]));
            parts.push(E('span', {}, [_('Конфиги: %s').format(awgInfo.available_profiles)]));
        }
        if (!awgInfo.installed && !awgInfo.available && !awgInfo.custom_build)
            parts.push(E('span', {}, [_('Требуется проверка пакетов')]));
        return E('div', { class: 'rw-awg-support', title: awgSupportText(awgInfo) }, parts);
    };

    option = section.option(form.TextValue, 'config', _('Конфигурация клиента'));
    option.rows = 6;
    option.monospace = true;
    option.modalonly = true;
    option.rmempty = false;
    ['amneziawg', 'wireguard', 'openvpn'].forEach(protocol => option.depends('protocol', protocol));
    option.depends({ protocol: 'vless', input_mode: 'json' });
    option.depends({ protocol: 'singbox', input_mode: 'json' });
    option.validate = function(sectionId, value) {
        if (uci.get(settings, sectionId, 'existing_ref')) return true;
        if (value.length > 65536)
            return _('Максимальный размер конфигурации 64 КБ.');
        const protocol = this.section.getOption('protocol').formvalue(sectionId);
        if (protocol === 'vless' || protocol === 'singbox') {
            try {
                const parsed = JSON.parse(value);
                return (parsed && typeof parsed === 'object') || _('Вставьте JSON-конфигурацию.');
            } catch (error) { return _('JSON содержит синтаксическую ошибку.'); }
        }
        if (protocol === 'openvpn')
            return /^\s*(client\s*$|remote\s+\S+)/m.test(value) ||
                _('Вставьте клиентскую конфигурацию OpenVPN.');
        return (/^\s*\[Interface\]\s*$/mi.test(value) && /^\s*\[Peer\]\s*$/mi.test(value)) ||
            _('Нужны секции [Interface] и [Peer].');
    };

    return map;
}

function serverChoice(node) {
    const parts = [node.label];
    if (!node.named && node.transport && node.transport !== node.protocol) parts.push(node.transport);
    if (node.protocol) parts.push(node.protocol === 'hysteria2' ? 'Hysteria 2' : node.protocol.toUpperCase());
    return serverLabel(parts.join(' · '));
}

function serverLabel(label) {
    // A pair of Unicode regional indicators indexes the local 26 × 26 sprite.
    const pieces = label.split(/([\u{1F1E6}-\u{1F1FF}]{2})/u);
    return E('span', { class: 'rw-server-label' }, pieces.map((piece, index) => {
        if (!(index % 2)) return piece;
        const [first, second] = Array.from(piece, letter => letter.codePointAt(0) - 0x1f1e6);
        return E('span', {
            class: 'rw-server-flag', 'aria-hidden': 'true',
            style: 'background-position:' + (-first * 20) + 'px ' + (-second * 15) + 'px'
        });
    }));
}

function subscriptionExpiry(value) {
    if (!Number.isInteger(value) || value <= 0)
        return _('Срок действия не указан');
    const expires = new Date(value * 1000);
    const date = expires.toLocaleDateString('ru-RU');
    const left = expires.getTime() - Date.now();
    if (left <= 0)
        return _('Срок истёк %s').format(date);
    const remaining = left < 86400000 ? _('меньше суток')
        : new Intl.RelativeTimeFormat('ru').format(Math.ceil(left / 86400000), 'day');
    return _('До %s · %s').format(date, remaining);
}

async function serverDialog(profile, action, save, current) {
    const message = E('p', { role: 'status', 'aria-live': 'polite' }, [_('Загрузка списка серверов…')]);
    const error = E('p', { role: 'alert', class: 'rw-library-error' });
    const input = E('div', { class: 'rw-server-input' });
    const summary = E('p', { class: 'rw-server-summary', hidden: true });
    let dropdown;
    let chosenEngine;
    const observer = { update() {}, fail: text => { error.textContent = text; } };
    const close = button(_('Закрыть'), () => ui.hideModal());
    const submit = button(_('Сохранить'), async () => {
        const value = dropdown.getValue();
        const selected = value === 'auto' ? '' : value;
        const previous = uci.get(settings, profile, 'preferred_node') || '';
        const before = uci.get(settings, profile, 'protocol');
        const engine = chosenEngine;
        if (selected === previous && engine === before) return;
        error.textContent = '';
        message.textContent = _('Сохранение…');
        submit.disabled = input.inert = close.disabled = true;
        try {
            if (engine !== before) uci.set(settings, profile, 'protocol', engine);
            if (selected) uci.set(settings, profile, 'preferred_node', selected);
            else uci.unset(settings, profile, 'preferred_node');
            await save();
            const state = await current();
            const operation = state.backup_profile === profile ? 'backup'
                : state.active_profile === profile && !state.paused ? 'activate' : '';
            if (operation && !await action(operation, profile, false, observer)) {
                uci.set(settings, profile, 'protocol', before);
                if (previous) uci.set(settings, profile, 'preferred_node', previous);
                else uci.unset(settings, profile, 'preferred_node');
                await save();
                message.textContent = _('Не удалось применить сервер. Возвращены прежние настройки профиля.');
            } else {
                message.textContent = _('Выбор сохранён.');
            }
        } catch (err) {
            error.textContent = err.message;
            message.textContent = '';
        } finally {
            submit.disabled = input.inert = close.disabled = false;
        }
    }, true);
    submit.disabled = true;
    ui.showModal(_('Серверы подписки'), [
        E('p', {}, [_('Выберите движок и сервер. Изменения вступят в силу после сохранения.')]),
        summary, input, message, error,
        E('div', { class: 'rw-actions rw-activate-actions' }, [submit, close])
    ], 'rw-servers-modal');

    try {
        let result = await listNodes(profile);
        if (result.fetch) {
            if (await action('nodes', profile, false, observer)) {
                result = await listNodes(profile);
            } else if (!result.nodes?.length) {
                message.textContent = '';
                return;
            }
        }
        const nodes = result.nodes || [];
        if (!nodes.length) throw new Error(_('В подписке нет совместимых серверов.'));
        const activeEngine = uci.get(settings, profile, 'protocol');
        const tabs = E('div', { class: 'rw-engine-tabs', role: 'group', 'aria-label': _('Движок') });
        const picker = E('div');
        const note = E('p', { class: 'rw-server-summary' });
        input.append(tabs, picker, note);
        const saved = uci.get(settings, profile, 'preferred_node') || '';
        const selections = new Map([[activeEngine, saved]]);
        const groups = new Map(['vless', 'singbox'].map(key =>
            [key, nodes.filter(node => (node.engine || activeEngine) === key)]));
        function choose(key) {
            if (chosenEngine === key) return;
            if (dropdown) selections.set(chosenEngine, dropdown.getValue());
            chosenEngine = key;
            for (const tab of tabs.children)
                tab.setAttribute('aria-pressed', String(tab.dataset.engine === key));
            const group = groups.get(key);
            const options = { auto: _('Автовыбор') };
            group.forEach(node => {
                options[node.id] = serverChoice(node);
            });
            const previous = selections.get(key);
            const value = Object.hasOwn(options, previous) ? previous : 'auto';
            dropdown = new ui.Dropdown(value, options, {
                multiple: false, optional: false, sort: ['auto', ...new Set(group.map(n => n.id))],
                select_placeholder: _('Предпочитаемый сервер')
            });
            const control = dropdown.render();
            control.setAttribute('aria-label', _('Предпочитаемый сервер'));
            picker.replaceChildren(control);
            message.textContent = previous && previous !== 'auto' && value === 'auto' ? _('Ранее выбранного сервера больше нет в подписке.') : '';
            error.textContent = '';
            note.textContent = key === 'vless' ? _('Xray поддерживает VLESS и стандартные ссылки Hysteria 2 с TLS. Создание соединения зависит от версии Xray.') :
                _('Для подключения нужен установленный sing-box. Поддержка протоколов зависит от сборки.');
            if (!group.some(n => n.protocol === 'hysteria2'))
                note.textContent += ' ' + _('В этой группе нет совместимых серверов Hysteria 2.');
            submit.disabled = false;
        }
        for (const [key, group] of groups) {
            const tab = button((key === 'vless' ? 'Xray' : 'sing-box') + ' (' + group.length + ')', () => choose(key));
            tab.dataset.engine = key;
            tab.disabled = !group.length;
            tabs.appendChild(tab);
        }
        summary.textContent = subscriptionExpiry(result.expires);
        summary.hidden = false;
        choose(groups.get(activeEngine)?.length ? activeEngine : nodes[0].engine);
    } catch (err) {
        error.textContent = err.message;
        message.textContent = '';
    }
}

return view.extend({
    load: function() {
        return Promise.all([status(), uci.load(settings), awgSupport().catch(() => ({}))]);
    },

    render: function(data) {
        const result = data[0];
        const project = this;
        const progress = E('span', { class: 'rw-badge rw-job-badge', role: 'status' }, []);
        const errorText = E('span', { role: 'alert' });
        const dismissError = () => { feedback.hidden = true; errorText.textContent = ''; };
        const feedback = E('div', { class: 'rw-feedback', hidden: true }, [
            errorText, button(_('Закрыть'), dismissError)
        ]);
        const showError = message => { feedback.hidden = false; errorText.textContent = message; };
        const commit = async () => {
            await commitProfiles(settings);
            await ui.changes.init();
        };
        const save = async () => {
            await uci.save();
            await commit();
        };
        let actionRunning = false;
        const action = async (cmd, profile = '', refresh = false, observer = null) => {
            const reportError = observer ? message => observer.fail(message) : showError;
            if (actionRunning) {
                reportError(_('Дождитесь завершения текущей операции.'));
                return false;
            }
            dismissError();
            actionRunning = true;
            progress.textContent = cmd === 'probe_vpn' ? _('Проверяем VPN…') : _('Запуск…');
            try {
                if (!await jobStart(cmd, profile))
                    throw new Error(_('Действие недоступно или уже выполняется другая операция.'));
                let reconnectAttempts = 0;
                for (let attempt = 0; observer?.wait || attempt < 150; attempt++) {
                    await new Promise(resolve => setTimeout(resolve, 1000));
                    let state;
                    try {
                        state = await jobStatus();
                        reconnectAttempts = 0;
                    } catch (error) {
                        if (!observer?.reconnect || ++reconnectAttempts > 25)
                            throw error;
                        observer.reconnect();
                        continue;
                    }
                    if (observer)
                        observer.update(state);
                    if (state.running)
                        continue;
                    if (state.action && state.action !== cmd)
                        throw new Error(_('Роутер уже обрабатывает другую операцию. Проверьте состояние и повторите попытку.'));
                    if (String(state.result) !== '0') {
                        if (String(state.reason).startsWith('singbox-') && jobErrors[state.reason]) {
                            const stats = await status().catch(() => ({}));
                            throw new Error(jobErrors[state.reason] + ' ОЗУ — ' + memoryLine(stats.ram_total_kb, stats.ram_available_kb)
                                + '. Flash — ' + memoryLine(stats.disk_total_kb, stats.disk_available_kb));
                        }
                        throw new Error(jobErrors[state.reason] || _('Операция завершилась ошибкой. Для диагностики запустите rw diag по SSH.'));
                    }
                    progress.textContent = cmd === 'probe_vpn' ? _('VPN отвечает') : _('Готово');
                    if (refresh)
                        location.reload();
                    return true;
                }
                progress.textContent = _('Операция ещё выполняется.');
                if (observer)
                    observer.fail(_('Операция ещё выполняется в фоне.'));
            }
            catch (error) {
                progress.textContent = '';
                reportError(error.message);
            }
            finally {
                actionRunning = false;
            }
            return false;
        };
        const profileSelect = E('select', { id: 'rw-primary-profile' });
        const backupSelect = E('select', { id: 'rw-backup-profile' });
        const awgHint = E('p', { class: 'rw-list-hint' }, [awgSupportText(data[2])]);
        let current = result;
        let preferred = uci.get(settings, 'ui', 'preferred_profile');
        let profileBusy = false;
        const availableProfiles = () => uci.sections(settings, 'profile').filter(section =>
            Object.hasOwn(protocols, section.protocol));
        function primaryProfile() {
            const ids = availableProfiles().filter(p => p.disabled !== '1').map(section => section['.name']);
            if (preferred === 'none' && !current.active_profile) return '';
            const primary = [preferred, current.active_profile].find(id => ids.includes(id));
            return primary || (ids.length === 1 && ids[0] !== current.backup_profile ? ids[0] : '');
        }
        const tunnelToggle = button('', ui.createHandlerFn(null, async () => {
            const primary = primaryProfile();
            const cmd = tunnelCommand(current, primary);
            if (cmd === 'choose') {
                document.getElementById('rw-tab-profiles').click();
                profileSelect.focus();
            } else if (cmd === 'activate') {
                await applyProfiles('primary', primary);
            } else {
                await action(cmd, '', true);
            }
        }));
        tunnelToggle.classList.add('rw-control-toggle', 'rw-tunnel-toggle');
        function updateTunnelToggle() {
            const primary = primaryProfile();
            const cmd = tunnelCommand(current, primary);
            tunnelToggle.textContent = cmd === 'pause' ? _('Выключить') :
                cmd === 'choose' ? _('Выбрать профиль') : _('Включить');
            tunnelToggle.dataset.action = cmd === 'pause' ? 'disable' : 'enable';
            const name = cmd === 'activate' ? uci.get(settings, primary, 'name') : '';
            tunnelToggle.title = cmd === 'pause' ? _('Переключить трафик на WAN') : name || _('Включить маршрутизацию через туннель');
            if (!tunnelToggle.classList.contains('spinning'))
                tunnelToggle.disabled = profileBusy || !current.project_auth;
        }
        const connect = button(_('Активировать профиль'), () => applyProfiles('primary', profileSelect.value), true);
        const saveBackup = button(_('Сохранить резерв'), () => applyProfiles('backup', profileSelect.value), true);
        const applyBoth = button(_('Применить профили'), () => applyProfiles('both', profileSelect.value), true);

        function updateProfileActions() {
            const primary = profileSelect.value;
            const backup = backupSelect.value;
            const unavailable = profileBusy || !current.project_auth || !!current.manual_off;
            const primaryReady = !unavailable && (primary ? !current.paused : hasPrimary());
            const backupChanged = backup !== (current.backup_profile || '');
            profileSelect.disabled = unavailable;
            backupSelect.disabled = unavailable;
            connect.disabled = !primaryReady;
            connect.textContent = primary || !hasPrimary() ? _('Активировать профиль') : _('Снять основной профиль');
            saveBackup.disabled = unavailable || (backup && uci.get(settings, backup, 'disabled') === '1') || (backup ? backup === current.active_profile : !current.backup_profile);
            applyBoth.disabled = !primaryReady || (primary === current.active_profile && !backupChanged && !!primary);
            updateTunnelToggle();
        }

        function hasPrimary() {
            return !!(current.tunnel || current.active_profile || (preferred && preferred !== 'none'));
        }

        function updateBackupChoices(backup) {
            const primary = profileSelect.value || current.active_profile;
            const eligible = availableProfiles().filter(section => !section.existing_ref && section['.name'] !== primary &&
                (section.disabled !== '1' || section['.name'] === current.backup_profile));
            backupSelect.replaceChildren(E('option', { value: '' }, [_('Без резерва')]), ...eligible.map(section =>
                E('option', { value: section['.name'], disabled: section.disabled === '1' || null },
                    [section.disabled === '1' ? _('%s (отключён)').format(section.name) : section.name])));
            backupSelect.value = eligible.some(section => section['.name'] === backup) ? backup : '';
            updateProfileActions();
        }

        backupSelect.addEventListener('change', updateProfileActions);
        profileSelect.addEventListener('change', () => {
            const backup = backupSelect.value;
            // Selecting the saved reserve as primary offers the current primary as reserve.
            updateBackupChoices(backup && backup === profileSelect.value && backup === current.backup_profile
                ? current.active_profile : backup);
        });
        function updateProfiles(primary = primaryProfile(), backup = current.backup_profile) {
            const profiles = availableProfiles().filter(p => p.disabled !== '1');
            profileSelect.replaceChildren(E('option', { value: '' }, [_('Без основного профиля')]), ...profiles.map(section =>
                E('option', { value: section['.name'] }, [section.name])));
            profileSelect.value = profiles.some(section => section['.name'] === primary) ? primary : '';
            updateBackupChoices(backup);
        }

        function profileProgress() {
            let running = true;
            let failed = false;
            let role = '';
            const history = [];
            const background = progress.closest('.rw-luci');
            const wasInert = background?.inert;
            const stage = E('p', { role: 'status', 'aria-live': 'polite' });
            const error = E('p', { role: 'alert', hidden: true });
            const spinner = E('span', { class: 'rw-install-spinner', 'aria-hidden': 'true' });
            const log = E('pre', { class: 'rw-list-report' });
            const hint = E('p', {}, [_('Дождитесь завершения установки и проверки туннеля. Действия временно недоступны.')]);
            const close = button(_('Закрыть'), () => {
                if (running) return;
                window.removeEventListener('beforeunload', warn);
                document.removeEventListener('click', guard, true);
                document.removeEventListener('keydown', guard, true);
                if (background) background.inert = wasInert;
                ui.hideModal();
            });
            close.disabled = true;
            const body = E('div', { class: 'rw-profile-progress', 'aria-busy': 'true', tabindex: '-1' }, [
                E('div', { class: 'rw-install-progress' }, [spinner, stage]),
                hint,
                error,
                E('details', {}, [E('summary', {}, [_('Сведения об операции')]), log]),
                E('div', { class: 'rw-activate-actions' }, [close])
            ]);
            function warn(event) {
                if (running) { event.preventDefault(); event.returnValue = ''; }
            }
            function guard(event) {
                if (event.key === 'Escape') {
                    event.preventDefault();
                    event.stopImmediatePropagation();
                    if (!running) close.click();
                } else if (event.key === 'Tab') {
                    const controls = [...body.querySelectorAll('summary, button:not(:disabled)')];
                    const index = controls.indexOf(document.activeElement);
                    const next = controls[(index + (event.shiftKey ? -1 : 1) + controls.length) % controls.length];
                    event.preventDefault();
                    next?.focus();
                } else if (!body.contains(event.target)) {
                    event.preventDefault();
                    event.stopImmediatePropagation();
                }
            }
            function update(message) {
                const text = role ? role + ': ' + message : message;
                stage.textContent = progress.textContent = text;
                if (history[history.length - 1] !== text) {
                    history.push(text);
                    log.textContent = history.join('\n');
                }
            }
            const dialog = {
                wait: true,
                role: label => { role = label; update(jobPhases.preflight); },
                update: state => update(jobPhases[state.phase] || jobPhases.preflight),
                stage: update,
                reconnect: () => update(jobPhases['network-restart']),
                fail: message => {
                    failed = true;
                    error.textContent = message;
                    error.hidden = false;
                    update(_('Ошибка') + ': ' + message);
                    showError(message);
                },
                finish: success => {
                    if (success) { role = ''; update(_('Профили применены')); }
                    else if (!failed) dialog.fail(_('Не удалось применить профили. Проверьте состояние роутера.'));
                    running = false;
                    spinner.hidden = true;
                    close.disabled = false;
                    body.setAttribute('aria-busy', 'false');
                    body.dataset.state = success ? 'done' : 'error';
                    hint.textContent = success ? _('Операция завершена. Можно закрыть окно.')
                        : _('Сведения об этапах доступны ниже. Если связь прервалась, проверьте состояние роутера перед повторной попыткой.');
                    close.focus();
                }
            };
            ui.showModal(_('Применение профилей'), [body], 'rw-activate-modal');
            if (background) background.inert = true;
            window.addEventListener('beforeunload', warn);
            document.addEventListener('click', guard, true);
            document.addEventListener('keydown', guard, true);
            update(_('Запуск…'));
            body.focus();
            return dialog;
        }

        async function runProfileJob(cmd, profile, dialog) {
            if (profile === 'none') return action(cmd, profile, false, dialog);
            dialog.stage(jobPhases.preflight);
            const check = await preflight(profile, cmd === 'backup' ? 'backup' : 'primary');
            if (check.awg_custom_build) throw new Error(jobErrors['awg-custom-build']);
            if (check.awg_blocked) throw new Error(jobErrors['awg-profile-too-new']);
            const packages = [...new Set(check.missing || [])];
            return action(cmd, profile, false, {
                ...dialog,
                update: state => {
                    const label = jobPhases[state.phase] || jobPhases.preflight;
                    dialog.stage(state.phase === 'packages' && packages.length
                        ? label + ' · ' + packages.join(', ') : label);
                }
            });
        }

        async function applyProfiles(mode, primary) {
            if (profileBusy || actionRunning) return;
            const backup = backupSelect.value;
            if (mode === 'backup' && backup && backup === current.active_profile) return;
            if (mode !== 'backup' && (primary ? current.paused : !hasPrimary())) return;
            profileBusy = true;
            updateProfileActions();
            dismissError();
            let success = false;
            const dialog = profileProgress();
            try {
                if (mode !== 'backup' && (!primary || mode === 'primary' || primary !== current.active_profile)) {
                    dialog.role(_('Основной профиль'));
                    const applied = primary ? await runProfileJob('activate', primary, dialog) : await action('clear_primary', '', false, dialog);
                    if (!applied) return;
                    current = await status();
                    preferred = primary || 'none';
                }
                if (mode !== 'primary' && ((mode === 'backup' && backup) || backup !== (current.backup_profile || ''))) {
                    dialog.role(_('Резервный профиль'));
                    if (!await runProfileJob('backup', backup || 'none', dialog)) return;
                    current = await status();
                }
                success = true;
            } catch (error) {
                dialog.fail(error.message);
            } finally {
                dialog.finish(success);
                profileBusy = false;
                updateProfiles(primary, success && mode !== 'primary' ? current.backup_profile : backup);
                if (success) awgSupport().then(info => { awgHint.textContent = awgSupportText(info); }).catch(() => {});
            }
        }

        const existing = E('div', { class: 'rw-component-list' });
        async function refreshExisting() {
            try {
                const { interfaces } = await installedInterfaces();
                const linked = new Set(availableProfiles().map(item => item.existing_ref).filter(Boolean));
                const candidates = interfaces.filter(item => !item.profile && !linked.has(item.id));
                existing.replaceChildren(...candidates.map(item => {
                    const description = item.up ? _('Поднят в OpenWrt') : _('Остановлен в OpenWrt');
                    const routing = item.routing;
                    const actions = [];
                    if (current.project_auth && !item.protected) {
                        actions.push(button(_('Добавить в профили'), ui.createHandlerFn(null, async () => {
                            if (!window.confirm(_('Передать «%s» в управление RouteWolf? При удалении профиля будет удалён и связанный интерфейс.').format(item.label))) return;
                            await save();
                            if (await action('adopt_interface', item.id)) await reloadProfiles();
                        })));
                    }
                    return E('div', { class: 'rw-existing-interface' }, [
                        E('div', {}, [E('strong', {}, [item.label]), E('small', {}, [
                            [protocols[item.protocol], description, routeNames[routing]].filter(Boolean).join(' · ')
                        ])]),
                        ...(actions.length ? [E('div', { class: 'rw-actions' }, actions)] : [])
                    ]);
                }));
                if (!candidates.length) existing.appendChild(E('p', {}, [_('Поддерживаемые интерфейсы OpenWrt отсутствуют.')]));
            } catch {
                existing.replaceChildren(E('p', { role: 'alert' }, [_('Не удалось загрузить интерфейсы OpenWrt.')]));
            }
        }
        async function reloadProfiles() {
            uci.unload(settings);
            await uci.load(settings);
            await project.map.render();
            current = await status();
            preferred = uci.get(settings, 'ui', 'preferred_profile');
            updateProfiles();
            await refreshExisting();
        }
        async function deleteProfile(id) {
            await save();
            if (!await action('remove_profile', id)) return;
            await reloadProfiles();
            ui.addNotification(null, E('p', {}, [_('Профиль удалён.')]), 'info');
        }
        async function onProfileSaved() {
            try {
                await commit();
                updateProfiles(profileSelect.value || primaryProfile(), backupSelect.value);
            } catch (error) {
                showError(error.message);
            }
        }
        const isOff = id => current.manual_off === id || uci.get(settings, id, 'disabled') === '1';
        const switchStatus = E('p', { class: 'rw-list-hint', role: 'status' });
        function refreshSwitches() {
            switchStatus.textContent = current.manual_off ?
                _('Основной профиль отключён до включения или перезагрузки. ') +
                (backupStates[current.backup_state] || _('Проверяем резерв…')) : '';
            switchStatus.hidden = !current.manual_off;
            document.querySelectorAll('.rw-profile-table [data-rw-toggle]').forEach(node => {
                const id = node.dataset.rwToggle;
                node.dataset.action = isOff(id) ? 'enable' : 'disable';
                node.textContent = isOff(id) ? _('Включить') : _('Отключить');
                node.disabled = !current.project_auth || (id === current.active_profile && !!current.paused);
            });
        }
        function rowSwitch(id) {
            const node = button(isOff(id) ? _('Включить') : _('Отключить'), ui.createHandlerFn(null, async () => {
                if (actionRunning || profileBusy) return;
                const off = isOff(id);
                if (!off && id === current.active_profile) {
                    if (!current.backup_profile || uci.get(settings, current.backup_profile, 'disabled') === '1')
                        return showError(jobErrors['reserve-required']);
                    const name = uci.get(settings, current.backup_profile, 'name') || current.backup_profile;
                    if (!window.confirm(_('Отключить основной профиль и проверить резерв «%s»? Пока резерв не отвечает, трафик может идти напрямую через провайдера.').format(name))) return;
                }
                try {
                    if (!await action(off ? 'profile_on' : 'profile_off', id)) return;
                    await reloadProfiles();
                    refreshSwitches();
                    if (current.manual_off) progress.textContent = _('Основной отключён');
                    else if (off && id === current.active_profile) progress.textContent = _('Запрошен возврат на основной');
                } catch (error) { showError(error.message); }
            }));
            node.dataset.rwToggle = id;
            node.dataset.action = isOff(id) ? 'enable' : 'disable';
            node.disabled = !current.project_auth || (id === current.active_profile && !!current.paused);
            return node;
        }
        this.map = profileForm(id => serverDialog(id, action, save, status), deleteProfile, data[2], onProfileSaved, rowSwitch);
        return this.map.render().then(node => {
            updateProfiles();
            refreshExisting();
            const listEditor = listPanel(result, save, action);
            const profiles = E('div', {}, [
                awgHint,
                E('div', { class: 'rw-compact-table rw-profile-table' }, [node]), switchStatus,
                E('div', { class: 'rw-profile-section' }, [
                    E('h3', {}, [_('Существующие интерфейсы OpenWrt')]), existing
                ]),
                E('div', { class: 'rw-actions rw-profile-actions' }, [
                    E('div', { class: 'rw-profile-picker' }, [
                        E('label', { for: 'rw-primary-profile' }, [_('Основной профиль')]), profileSelect, connect
                    ]),
                    applyBoth
                ]),
                E('div', { class: 'rw-actions rw-profile-actions' }, [
                    E('div', { class: 'rw-profile-picker' }, [
                        E('label', { for: 'rw-backup-profile' }, [_('Резервный профиль')]), backupSelect, saveBackup
                    ])
                ]),
                E('p', { class: 'rw-list-hint' }, [
                    _('Чтобы поменять профили местами, выберите текущий резерв основным и нажмите «Применить профили».')
                ])
            ]);
            refreshSwitches();
            const controls = servicePanel(result, action, showError, save);
            const diagnostics = diagnosticsPanel(action);
            const serviceRoutes = serviceRoutesPanel(save, action);
            const liveStatus = E('div', {}, [statusPanel(result)]);
            const badge = statusBadge(result.link_state);
            badge.setAttribute('aria-live', 'polite');
            poll.add(async () => {
                const panel = liveStatus.closest('.rw-panel');
                if (!panel || document.hidden || actionRunning || profileBusy)
                    return;
                try {
                    const snapshot = await status();
                    if (actionRunning || profileBusy) return;
                    current = snapshot;
                    refreshSwitches();
                    liveStatus.replaceChildren(statusPanel(current));
                    const [label, tone] = linkStates[current.link_state] || linkStates.none;
                    if (badge.textContent !== label)
                        badge.textContent = label;
                    badge.dataset.state = tone;
                    updateProfileActions();
                } catch (error) {
                    // Leave the previous state visible if a poll was interrupted.
                }
            }, 15);
            return E('div', { class: 'rw-luci', keydown: event => {
                if (event.key === 'Escape' && !feedback.hidden) dismissError();
            } }, [
                E('link', { rel: 'stylesheet', href: L.resource('view/routewolf/manage.css') + '?v=101' }),
                activateTabs([
                    ['overview', _('Обзор'), liveStatus],
                    ['profiles', _('Профили'), profiles],
                    ['lists', _('Списки'), listEditor.panel, listEditor.open],
                    ['categories', _('Сервисы'), serviceRoutes],
                    ['diagnostics', _('Диагностика'), diagnostics.panel, diagnostics.open],
                    ['service', _('Управление'), controls]
                ], E('div', { class: 'rw-title-row' }, [
                    E('h2', {}, ['RouteWolf']),
                    badge
                ]), progress, tunnelToggle, feedback)
            ]);
        });
    },

    handleSave: null,
    handleSaveApply: null,
    handleReset: null
});
