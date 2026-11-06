# Nexus для iPhone · Nexus for iPhone

[Русский](#русский) · [English](#english)

## Русский

### Что это

Приложение Nexus для iPhone на SwiftUI. Сеть, доверие и файлы идут через Rust-ядро ([nexus-core](../nexus-core)) по `NXS1`. Xcode сам собирает ядро под iPhone при каждой сборке. Общее описание проекта: [README.md](../README.md).

### Что умеет

- **Устройства.** Вкладка Devices: подтвердить устройство, а свайпом влево убрать или заблокировать его. Оттуда же открывается Device info. Новое сопряжение подтверждается Face ID, Touch ID или паролем iPhone.
- **Файлы** в обе стороны. Полученные файлы лежат в папке Nexus, её видно в «Файлах»: «На iPhone → Nexus». Кнопка Show in Files у полученного файла открывает «Файлы» прямо на нём. Из системного меню «Поделиться» Nexus принимает файл и спрашивает, на какой компьютер его отправить.
- **Буфер обмена** с компьютерами и Android: текст и фото. С iPhone буфер уходит кнопкой Paste: в фоне iOS останавливает приложение, и само оно копирование не видит.
- **Камера и микрофон для компьютера.** iPhone снимает камеру и микрофон и шлёт их на доверенный Mac или ПК. Захват идёт, только пока Nexus на экране, и всё это время экран не гаснет.
- **Найти устройство.** iPhone пищит по команде с другого устройства и сам вызывает звук на другом. Команда идёт по Bluetooth и по сети. Свёрнутый или заблокированный iPhone тоже пищит, если его вызывает Mac или другой iPhone: iOS прячет объявление в фоновую область, которую видят только устройства Apple. Windows и Android находят iPhone, только пока Nexus на экране. После смахивания из списка приложений команда не дойдёт, пока Nexus снова не откроют. iOS приостанавливает свёрнутые приложения, поэтому в фоне эта функция работает в узких рамках: чтобы найти iPhone вдали от компьютера или после смахивания Nexus, надёжнее «Локатор» (Find My).
- **Device info.** Модель, система и батарея этого iPhone и доверенных устройств рядом.

### Что нужно

- Mac с Xcode. Command Line Tools, которыми собирается приложение Mac, iPhone-сборку не делают.
- Rust ([rustup](https://rustup.rs)). Нужные цели `aarch64-apple-ios` и `aarch64-apple-ios-sim` скрипт сборки добавляет сам.
- iPhone с iOS 17 или новее.
- Apple ID. Бесплатного хватает, чтобы поставить на свой iPhone.

### Сборка

Откройте `nexus-ios/Nexus.xcodeproj` в Xcode. Перед компиляцией Xcode запускает `Scripts/build-core.sh`: тот собирает `libnexus_ffi.a` под телефон или под симулятор.

Проверить, что всё компилируется, можно из терминала, без подписи и без телефона:

```bash
cd nexus-ios
xcodebuild -project Nexus.xcodeproj -scheme Nexus -configuration Debug \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

### Установка и запуск

1. Один раз откройте Xcode, чтобы он докачал компоненты.
2. Подключите iPhone кабелем и нажмите на телефоне «Доверять».
3. Вверху Xcode вместо симулятора выберите свой iPhone.
4. Цель Nexus → Signing & Capabilities: включите Automatically manage signing и выберите свою Apple ID в Team. Если Xcode скажет, что bundle id `local.nexus.ios` занят, допишите своё, например `local.nexus.ios.123`.
5. Нажмите Run. Если iPhone пишет, что разработчик не доверенный: «Настройки → Основные → VPN и управление устройством» → доверить своей Apple ID.

С бесплатной Apple ID установка живёт около 7 дней, потом нажмите Run снова. Отдельный IPA для своего iPhone не нужен.

IPA для установки без кнопки Run: Product → Archive, затем Distribute App → Debugging или Release Testing. Для телефона, не подключённого к этому Xcode, и для TestFlight нужен платный Apple Developer Program.

### Тесты

Тесты лежат в `NexusDeviceTests`. В Xcode: Product → Test (⌘U), на подключённом iPhone или в симуляторе.

### Первый запуск

Разрешите локальную сеть, Bluetooth, камеру и микрофон. Без локальной сети iPhone не увидит компьютеры, без Bluetooth не будет «найти устройство».

### Полезно знать

- Разделы — вкладки внизу экрана: Devices, Files, Clipboard, Camera & Mic, Find. Настройки (имя iPhone, папка для файлов) — шестерёнка справа вверху.
- Уход приложения в фон останавливает и камеру, и микрофон. Пункт управления их не останавливает. Шторка уведомлений для iOS — уход в фон, поэтому Nexus ждёт 20 секунд: микрофон под шторкой работает, камера стоит на паузе, а после закрытия шторки всё продолжается. Если не вернуться за 20 секунд, захват останавливается.
- Пункт Remote camera на Mac скрыт: системная камера для других программ на Mac требует платный Apple Developer Program. Картинку с iPhone на Mac видно в OBS, а на Windows — как камеру Nexus Camera.

## English

### What it is

The Nexus app for iPhone, in SwiftUI. The network, trust, and files go through the Rust core ([nexus-core](../nexus-core)) over `NXS1`. Xcode builds the core for iPhone on every build. Project overview: [README.md](../README.md).

### What it does

- **Devices.** The Devices tab trusts a device, and a swipe to the left removes or blocks it. Device info opens from there too. A new pairing is confirmed with Face ID, Touch ID, or the iPhone passcode.
- **Files** both ways. Received files go to the Nexus folder, which the Files app lists under On My iPhone › Nexus. Show in Files on a received file opens Files right on it. From the system Share sheet, Nexus takes a file and asks which computer should get it.
- **Clipboard** with computers and Android: text and photos. From the iPhone the clipboard leaves with the Paste button: iOS stops the app in the background, so it cannot see copies on its own.
- **Camera and microphone for a computer.** The iPhone captures its camera and microphone and sends them to a trusted Mac or PC. Capture runs only while Nexus is on screen, and the screen stays awake meanwhile.
- **Find device.** The iPhone beeps on another device's command and rings other devices. The command goes over Bluetooth and over the network. A backgrounded or locked iPhone beeps too when a Mac or another iPhone rings it: iOS moves the advertisement into a background area that only Apple devices see. Windows and Android find the iPhone only while Nexus is on screen. After a swipe away from the app switcher the command does not arrive until Nexus is opened again. iOS suspends apps in the background, so this feature works within narrow limits there: to find an iPhone away from the computer, or after Nexus was swiped away, Find My is the more reliable choice.
- **Device info.** Model, system, and battery of this iPhone and of trusted devices nearby.

### Requirements

- A Mac with Xcode. The Command Line Tools that build the Mac app cannot build for iPhone.
- Rust ([rustup](https://rustup.rs)). The build script adds the `aarch64-apple-ios` and `aarch64-apple-ios-sim` targets itself.
- An iPhone with iOS 17 or newer.
- An Apple ID. A free one is enough for your own iPhone.

### Build

Open `nexus-ios/Nexus.xcodeproj` in Xcode. Before compiling, Xcode runs `Scripts/build-core.sh`, which builds `libnexus_ffi.a` for the phone or the simulator.

To check that everything compiles from a terminal, without signing or a phone:

```bash
cd nexus-ios
xcodebuild -project Nexus.xcodeproj -scheme Nexus -configuration Debug \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

### Install and run

1. Open Xcode once so it downloads its components.
2. Connect the iPhone with a cable and tap Trust on the phone.
3. At the top of Xcode pick your iPhone instead of a simulator.
4. Nexus target → Signing & Capabilities: turn on Automatically manage signing and pick your Apple ID as the Team. If Xcode says the bundle id `local.nexus.ios` is taken, add something of your own, such as `local.nexus.ios.123`.
5. Press Run. If the iPhone says the developer is not trusted: Settings → General → VPN & Device Management → trust your Apple ID.

With a free Apple ID the install lasts about 7 days; then press Run again. A separate IPA is not needed for your own iPhone.

An IPA to install without Run: Product → Archive, then Distribute App → Debugging or Release Testing. A phone that is not connected to this Xcode, and TestFlight, need a paid Apple Developer Program membership.

### Tests

The tests are in `NexusDeviceTests`. In Xcode: Product → Test (⌘U), on a connected iPhone or in the simulator.

### First launch

Allow Local Network, Bluetooth, the camera, and the microphone. Without Local Network the iPhone does not see the computers; without Bluetooth there is no Find device.

### Good to know

- The sections are tabs at the bottom of the screen: Devices, Files, Clipboard, Camera & Mic, and Find. Settings (the iPhone name and the save folder) is the gear at the top right.
- Sending the app to the background stops both the camera and the microphone. Control Center does not stop them. iOS treats Notification Center as leaving the app, so Nexus waits 20 seconds: the microphone keeps running under it, the camera pauses, and both go on once it is closed. If the app does not come back within 20 seconds, capture stops.
- The Mac hides Remote camera: a system camera for other apps on a Mac needs a paid Apple Developer Program membership. The iPhone picture shows in OBS on a Mac and as the Nexus Camera on Windows.
