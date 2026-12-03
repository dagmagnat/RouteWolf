#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Offline Windows frontend for the verified C20 ISP 8 -> 16 MiB profile."""
import argparse
import hashlib
import json
from pathlib import Path
import sys
import threading
from datetime import datetime

import c20_isp_16m as fw

HERE = Path(__file__).resolve().parent


def verify_bundle():
    manifest = json.loads((HERE / 'bundle-sha256.json').read_text(encoding='utf-8'))
    for name in ('lzma-known-size.exe', 'c20_isp_16m.py', 'convert_openwrt.py'):
        expected = manifest['sha256'][name]
        fw.require(hashlib.sha256((HERE / name).read_bytes()).hexdigest() == expected,
                   'Повреждён файл комплекта: ' + name)


def detect(source):
    digest = fw.sha(source.read_bytes())
    for version, known in fw.BASES.items():
        if digest == known:
            return version, digest
    raise ValueError('Этот образ не поддерживается. Нужен оригинальный C20 v4 sysupgrade '
                     'OpenWrt 23.05.6 или 24.10.8. Дампы, обычный C20 v5, '
                     'другие модели и уже изменённые образы не конвертируются.')


def convert(source, output, dump=None, read2=None):
    verify_bundle()
    source, output = source.resolve(), output.resolve()
    fw.require(source.is_file(), 'Не найден исходный файл.')
    version, digest = detect(source)
    fw.require(not output.exists(), 'Папка результата уже существует. Выбери новую папку.')
    fw.require(bool(dump) == bool(read2), 'Для полного образа нужны два независимых чтения flash.')
    if dump and read2:
        fw.require(dump.resolve() != read2.resolve(), 'Укажи два разных файла чтения.')
        a, b = dump.read_bytes(), read2.read_bytes()
        fw.require(len(a) == 0x800000 and a == b, 'Нужны два одинаковых дампа исходной flash 8 МиБ.')
        fw.require(b'U-Boot 1.1.3' in a[:fw.LOW_START] and b'W25Q128BV' in a[:fw.LOW_START]
                   and a[0x7f0000:0x7f0002] == b'\x28\x76'
                   and a[0x7f8000:0x7f8002] == b'\x10\x76', 'Дамп не соответствует профилю C20 ISP.')
    try:
        # A Windows conversion retains official rootfs bytes. The separately
        # built router-test firmware includes an additional Linux rootfs fix.
        fw.prepare(source, output, HERE / 'lzma-known-size.exe', version, customize_web=False)
        if dump and read2:
            fw.assemble(dump, read2, output / 'firmware-16m-payload.bin',
                        output / 'PROGRAMMER-PRIVATE-16MiB.bin')
        fw.require(fw.sha(source.read_bytes()) == digest, 'Исходный файл изменился во время обработки.')
        report = json.loads((output / 'build-report.json').read_text(encoding='utf-8'))
        report.update(original_file_unchanged=True, converter_platform=sys.platform,
                      supported_hardware='Archer C20(ISP) v5 with the verified v4 layout and 16 MiB flash',
                      automatic_flashing=False, native_encoder='LZMA SDK 4.65 C, known size, no EOS',
                      official_rootfs_retained=True)
        (output / 'conversion-report.json').write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
        (output / 'ВАЖНО.txt').write_text(
            'Только Archer C20(ISP) v5 с проверенной разметкой v4 и физической flash 16 МиБ.\n'
            'Это изменение разметки DTB, а не дописывание нулей к файлу.\n'
            'Для обновления уже переделанного роутера: файл *sysupgrade.bin.\n'
            'Полный PROGRAMMER-PRIVATE-16MiB.bin создаётся только при двух дампах; '
            'он содержит частные данные и предназначен только для программатора.\n'
            'Не применять к обычному C20 v4/v5 с 8 МиБ или к заводскому веб-интерфейсу.\n'
            'Конвертер сохраняет официальный rootfs и НЕ добавляет русский язык, '
            'RouteWolf или исправление тайм-аута LuCI из отдельной тестовой сборки.\n'
            'Автоматическая прошивка не выполнялась. Перед записью нужны резервная копия, '
            'проверка SHA256 и совместимости именно своего устройства.\n', encoding='utf-8')
        return output / report['sysupgrade_file']
    except Exception:
        if output.is_dir():
            (output / 'FAILED-DO-NOT-FLASH.txt').write_text(
                'Конвертация не завершена. Файлы этой папки не использовать для прошивки.\n', encoding='utf-8')
        raise


def gui():
    import tkinter as tk
    from tkinter import filedialog, messagebox, ttk
    root = tk.Tk()
    root.title('OpenWrt 8 → 16 МиБ — C20 ISP')
    root.geometry('700x370')
    root.minsize(630, 350)
    box = ttk.Frame(root, padding=18)
    box.pack(fill='both', expand=True)
    ttk.Label(box, text='Archer C20(ISP) v5 • физическая flash 16 МиБ',
              font=('Segoe UI', 13, 'bold')).pack(anchor='w')
    ttk.Label(box, text='Оригинальные C20 v4: OpenWrt 23.05.6 / 24.10.8. Версия определяется по SHA256.',
              wraplength=650).pack(anchor='w', pady=(8, 15))
    source = tk.StringVar()
    row = ttk.Frame(box)
    row.pack(fill='x')
    ttk.Entry(row, textvariable=source).pack(side='left', fill='x', expand=True)
    ttk.Button(row, text='Образ .bin…', command=lambda: source.set(
        filedialog.askopenfilename(parent=root, filetypes=[('Firmware', '*.bin'), ('All', '*.*')])
        or source.get())).pack(side='left', padx=(10, 0))
    full = tk.BooleanVar()
    ttk.Checkbutton(box, text='Дополнительно полный образ для программатора (нужны 2 чтения flash)',
                    variable=full).pack(anchor='w', pady=(15, 8))
    status = tk.StringVar(value='Исходный файл не перезаписывается. WSL и интернет для конвертации не нужны.')
    ttk.Label(box, textvariable=status, wraplength=650).pack(anchor='w', pady=8)
    progress = ttk.Progressbar(box, mode='indeterminate')
    progress.pack(fill='x', pady=8)
    busy = [False]

    def close():
        if busy[0]:
            messagebox.showinfo('Конвертация выполняется', 'Дождись завершения проверки файлов.', parent=root)
        else:
            root.destroy()
    root.protocol('WM_DELETE_WINDOW', close)

    def start():
        dump = read2 = None
        try:
            src = Path(source.get())
            version, _ = detect(src)
            if full.get():
                a = filedialog.askopenfilename(parent=root, title='Первое чтение исходной flash 8 МиБ')
                if not a: return
                b = filedialog.askopenfilename(parent=root, title='Второе независимое чтение той же flash')
                if not b: return
                dump, read2 = Path(a), Path(b)
            parent = filedialog.askdirectory(parent=root, title='Папка для нового каталога результата')
            if not parent: return
            out = Path(parent) / ('C20-ISP-16M-' + version + '-' + datetime.now().strftime('%Y%m%d-%H%M%S'))
        except Exception as e:
            messagebox.showerror('Проверка входного файла', str(e), parent=root)
            return
        button.configure(state='disabled')
        busy[0] = True
        progress.start()
        status.set('Конвертация ' + version + '. Проверка DTB, ядра, rootfs и контрольных сумм…')

        def finish(result=None, error=None):
            progress.stop()
            busy[0] = False
            button.configure(state='normal')
            if error:
                status.set('Конвертация остановлена.')
                messagebox.showerror('Ошибка', error, parent=root)
            else:
                status.set('Готово: ' + str(result))
                messagebox.showinfo('Готово', 'Результат:\n' + str(result) + '\n\nАвтоматическая прошивка не выполнялась.', parent=root)

        def work():
            try:
                result = convert(src, out, dump, read2)
                root.after(0, lambda: finish(result=result))
            except Exception as e:
                error = str(e)
                root.after(0, lambda: finish(error=error))
        threading.Thread(target=work, daemon=True).start()

    button = ttk.Button(box, text='Проверить и конвертировать', command=start)
    button.pack(anchor='e', pady=(12, 0))
    root.mainloop()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', nargs='?', type=Path)
    parser.add_argument('--output', type=Path)
    parser.add_argument('--dump', type=Path)
    parser.add_argument('--read2', type=Path)
    args = parser.parse_args()
    if args.source is None:
        gui()
        return
    if args.output is None:
        parser.error('--output must name a NEW output directory')
    print(convert(args.source, args.output, args.dump, args.read2))


if __name__ == '__main__':
    try:
        main()
    except Exception as error:
        print('Ошибка: ' + str(error), file=sys.stderr)
        sys.exit(1)
