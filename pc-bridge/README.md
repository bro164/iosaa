# Quest VR · ПК-мост (pc-bridge)

Состоит из двух частей:

1. **`server.py`** — принимает от iPhone позу головы, руки и «ходьбу», сглаживает руки (One Euro), стримит окно SteamVR обратно.
2. **Драйвер SteamVR `quest_bridge`** (`driver/`) — создаёт в SteamVR виртуальный шлем и два контроллера «Vive»,
   поэтому руки работают в Roblox VR и любых играх SteamVR. Python не умеет создавать устройства SteamVR, поэтому драйвер на C++.

## Установка (Windows 10/11)

### 1. Драйвер
1. На GitHub открой **Actions → Build SteamVR driver → последний запуск → Artifacts → `quest-bridge-driver`**, скачай и распакуй
   в папку без кириллицы и пробелов, например `C:\quest_bridge` (внутри должен лежать `driver.vrdrivermanifest`).
2. Запусти `install-driver.bat "C:\quest_bridge"` (он вызывает `vrpathreg.exe adddriver`). Перезапусти SteamVR.
   Вручную: `"…\SteamVR\bin\win64\vrpathreg.exe" adddriver "C:\quest_bridge"`.

Локальная сборка: `git clone https://github.com/ValveSoftware/openvr`, затем
`cmake -S driver -B build -A x64 -DOPENVR_HEADERS=<openvr>/headers && cmake --build build --config Release`,
DLL положить в `quest_bridge\bin\win64\`.

### 2. Python-сервер
1. Установи Python 3.10+ (галочка *Add to PATH*).
2. Дважды кликни `start-bridge.bat` (поставит зависимости и запустит сервер) либо:
   `pip install -r requirements.txt` и `python server.py`.
3. Сервер напишет IP компьютера — введи его в приложении на iPhone (Настройки → Изменить IP ПК).
4. Разреши Python в брандмауэре Windows: **UDP 9943** и **TCP 9944** (локальная сеть, ПК и iPhone — в одной Wi-Fi).

### 3. Запуск игры
1. Запусти `server.py`, потом SteamVR. Драйвер откроет окно «Headset Window» (2160×1080) — сервер снимает именно его.
   Окно не закрывай и не перекрывай другими окнами (можно свернуть на второй монитор: `windowX/windowY` в `quest_bridge\resources\settings\default.vrsettings`).
2. На iPhone: лобби → **Подключиться к SteamVR (ПК)**.
3. Запусти Roblox, включи VR в настройках Roblox (SteamVR должен быть запущен до игры).
4. Мост работает, пока ты сам не закроешь окно/процесс. Если закрыть SteamVR, iPhone вернётся в лобби.

## Жесты
| Жест | Действие |
|---|---|
| **ОК-знак** (большой+указательный — кольцо, остальные пальцы выпрямлены) | Trigger / клик в меню |
| **Кулак** | Grip (хват) |
| **Махи обеими руками вверх-вниз** (как при ходьбе) | Движение вперёд: левый трекпад «Vive» отдаёт Y=0…1 |
| Поворот кисти | Поворот (roll) контроллера |
| Поворот головы | Поворот камеры |

## Параметры `server.py`
`--hand-gain` (дальность рук), `--min-cutoff`/`--beta` (сглаживание), `--head-height`, `--fps`, `--quality`,
`--width/--height` (размер SBS-кадра), `--source window|monitor|auto`, `--window-title`, `--mode sbs|mono`, `--swap-eyes`, `--no-filter`.

## Протокол
UDP iPhone→ПК, 60 Гц, 106 байт, little-endian: `"QVR2" seq:u32 head(x,y,z,w):4f move(x,y):2f` + 2×рука
`flags:u8 (1=tracked,2=trigger,4=grip) pos:3f quat:4f trigger:f grip:f`.
TCP ПК→iPhone: `u32 big-endian длина` + JPEG (SBS), длина `0` = «ПК остановлен».
Сервер → драйвер: UDP `127.0.0.1:9945`, пакет `"QVD2"` (118 байт).

## Если что-то не работает
* iPhone пишет «ПК недоступен» — проверь IP, Wi-Fi, брандмауэр, что `server.py` запущен.
* Мост сам ищет окно шлема (процесс `vrcompositor.exe`) и поднимает его поверх остальных; в консоли будет строка `[video] источник кадра: ...`.
  Если там написано «монитор», окно не найдено — выполни `py -3 server.py --list-windows` и пришли вывод.
* Чёрный кадр, пока не запущена VR-игра, — это нормально: SteamVR ничего не рисует в окно шлема без приложения. Запусти Roblox VR / SteamVR Home.
* Чёрный экран при стриме — окно шлема перекрыто (используй без `--no-topmost`) или SteamVR ушёл в режим ожидания (драйвер теперь не даёт ему уснуть).
* SteamVR не видит шлем — драйвер не зарегистрирован (`vrpathreg.exe show`), либо в `steamvr.vrsettings` `"activateMultipleDrivers": true`.
* Движение в Roblox не работает — в Roblox VR используется трекпад/стик левой руки; проверь привязки в SteamVR → Настройки → Контроллеры.
