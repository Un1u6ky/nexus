# Nexus для Android · Nexus for Android

[Русский](#русский) · [English](#english)

## Русский

### Что это

Приложение Nexus для телефона на Android, на Kotlin. Сеть, доверие и файлы идут через Rust-ядро ([nexus-core](../nexus-core)) по `NXS1`. Сборка сама собирает ядро под телефон (`libnexus_ffi.so`). Общее описание проекта: [README.md](../README.md).

Исходники окна — в `nexus-app`, вызовы ядра через JNI — в `core`, экраны — в `features`.

### Что умеет

- **Устройства.** Вкладка Devices: подтвердить, заблокировать или убрать устройство. Кнопка ⓘ вверху открывает Device info. Новое сопряжение подтверждается отпечатком, лицом или паролем экрана блокировки.
- **Работа в фоне.** Включается в настройках: «Keep running in the background», по умолчанию выключено. Тогда Nexus работает и когда закрыт: в шторке висит уведомление, а ядро, сеть и Bluetooth не засыпают, в том числе после перезагрузки телефона.
- **Файлы** в обе стороны, в том числе когда Nexus закрыт. Полученный файл сохраняется в «Загрузки/Nexus» или в выбранную папку, а кнопка Show in folder открывает эту папку в «Файлах». Из системного меню «Поделиться» Nexus принимает файл и спрашивает, на какой компьютер его отправить.
- **Буфер обмена** с компьютерами и iPhone: текст и фото. С компьютера на телефон он приходит всегда, сам. С телефона уходит кнопкой Paste в приложении или кнопкой Send clipboard прямо в уведомлении Nexus: читать буфер в фоне Android не даёт никому, поэтому нужно одно касание.
- **Камера и микрофон для компьютера.** Телефон снимает камеру и микрофон и шлёт их на доверенный Mac или ПК. Захват идёт, только пока Nexus на экране, и всё это время экран не гаснет.
- **Найти устройство.** Телефон пищит по команде с другого устройства в любой момент, пока включена работа в фоне, и сам вызывает звук на другом. Команда идёт по Bluetooth и по сети.
- **Device.** Модель, система и батарея этого телефона и доверенных устройств рядом.

### Что нужно

- Телефон с Android 8 или новее.
- JDK 17 или новее.
- Android SDK: Platform 37, Build-Tools 37, NDK `28.2.13676358`, CMake `3.22.1` и Platform-Tools. Их ставит Android Studio или одни command-line tools: Studio не обязательна.
- Rust ([rustup](https://rustup.rs)) с целями `aarch64-linux-android` и `x86_64-linux-android`.
- [Gradle 9.3.1](https://services.gradle.org/distributions/gradle-9.3.1-bin.zip). Скрипта `gradlew` в каталоге нет, нужная версия записана в `gradle/wrapper/gradle-wrapper.properties`.

### Сборка

Сборка идёт из терминала одной командой Gradle на Mac, Windows и Linux. Первая сборка сама вызывает Rust и кладёт `libnexus_ffi.so` в `core/src/main/jniLibs`. Готовый файл — `nexus-android/app/Nexus.apk`.

В `nexus-android/local.properties` одна строка с путём к SDK. Файл не коммитится, слэши прямые:

```text
sdk.dir=/Users/NAME/Library/Android/sdk
```

На Windows путь вида `C:/Users/NAME/AppData/Local/Android/Sdk`.

**Mac без Android Studio.** Один раз подготовить:

```bash
brew install openjdk@17
rustup target add aarch64-linux-android x86_64-linux-android
```

Android command-line tools: архив «Command line tools only» со страницы [developer.android.com/studio](https://developer.android.com/studio#command-line-tools-only). Распакуйте его так, чтобы получился путь `~/Library/Android/sdk/cmdline-tools/latest/bin/sdkmanager`, и поставьте остальное:

```bash
SDKM=~/Library/Android/sdk/cmdline-tools/latest/bin/sdkmanager
JAVA_HOME=/opt/homebrew/opt/openjdk@17 $SDKM --licenses
JAVA_HOME=/opt/homebrew/opt/openjdk@17 $SDKM "platform-tools" "platforms;android-37" \
  "build-tools;37.0.0" "ndk;28.2.13676358" "cmake;3.22.1"
```

Gradle: распакуйте `gradle-9.3.1-bin.zip` в `~/.gradle/`. Сборка, из `nexus-android`:

```bash
export JAVA_HOME=/opt/homebrew/opt/openjdk@17 ANDROID_HOME=$HOME/Library/Android/sdk
~/.gradle/gradle-9.3.1/bin/gradle :nexus-app:assembleDebug
```

**Windows.** PowerShell, из `nexus-android`. `JAVA_HOME` может указывать на JDK внутри Android Studio. Каталог `bin` Gradle и `%USERPROFILE%\.cargo\bin` должны быть в PATH:

```powershell
$env:JAVA_HOME = "C:\Program Files\Android\Android Studio\jbr"
$env:ANDROID_HOME = "$env:LOCALAPPDATA\Android\Sdk"
gradle :nexus-app:assembleDebug
```

**Android Studio.** File → Open, выберите папку `nexus-android` (не весь репозиторий), дождитесь Gradle Sync. Если Studio предложит создать Gradle Wrapper, согласитесь.

### Установка и запуск

Готовый APK на подключённый телефон (`adb` лежит в `platform-tools` внутри SDK):

```bash
adb install -r app/Nexus.apk
```

Перед этим на телефоне: «Настройки → О телефоне», семь раз нажать номер сборки, включить отладку по USB и разрешить её на экране телефона после подключения. APK можно и просто скопировать на телефон и открыть.

Из Android Studio: выберите телефон вверху окна и нажмите Run. Эмулятор: Device Manager → Create Device, Pixel с образом API 35 хватит, потом Run.

### Тесты

Тесты каждой возможности лежат в `features/<name>/src/test`:

```bash
~/.gradle/gradle-9.3.1/bin/gradle :file-transfer:test :find-device:test :remote-camera:test :device:test
```

### Первый запуск

Разрешите камеру, микрофон, устройства поблизости, Bluetooth и уведомления. Без них не будет камеры, микрофона, «найти устройство» и работы в фоне.

Если включили работу в фоне, в настройках Nexus нажмите «Allow background work»: Android перестанет усыплять сеть Nexus. На Xiaomi, Redmi и POCO ещё нажмите «Open app settings», включите «Автозапуск» и в «Контроле активности» выберите «Нет ограничений», иначе MIUI всё равно закроет Nexus.

### Полезно знать

- Разделы — вкладки внизу экрана: Devices, Files, Clipboard, Media (камера и микрофон) и Find. Настройки — шестерёнка справа вверху, они выезжают снизу. Тема следует тёмному режиму системы, на Android 12 и новее цвета берутся из обоев.
- Камера и микрофон работают только на экране: Android не даёт включать их из фона.
- В фоне Bluetooth работает в экономном режиме и ищет только устройства Nexus. Батарея всё равно тратится больше, чем без фоновой работы: если важен каждый процент, её можно выключить.
- Если работу в фоне выключить, Nexus держит радио ещё пять минут после ухода из приложения и потом засыпает до следующего открытия.
- Пункт Remote camera на Mac скрыт: системная камера для других программ на Mac требует платный Apple Developer Program. Картинку с телефона на Mac видно в OBS, а на Windows — как камеру Nexus Camera.

## English

### What it is

The Nexus app for an Android phone, in Kotlin. The network, trust, and files go through the Rust core ([nexus-core](../nexus-core)) over `NXS1`. The build compiles the core for the phone itself (`libnexus_ffi.so`). Project overview: [README.md](../README.md).

The window sources live in `nexus-app`, the JNI calls into the core in `core`, and the screens in `features`.

### What it does

- **Devices.** The Devices tab trusts, blocks, or removes a device. The ⓘ button at the top opens Device info. A new pairing is confirmed with a fingerprint, face, or the lock-screen passcode.
- **Background work.** Turned on in Settings: Keep running in the background, off by default. Nexus then keeps working when it is closed: a notification stays in the shade, and the core, the network, and Bluetooth stay awake, also after the phone restarts.
- **Files** both ways, also while Nexus is closed. A received file is saved to Download/Nexus or a chosen folder, and Show in folder opens that folder in the Files app. From the system Share sheet, Nexus takes a file and asks which computer should get it.
- **Clipboard** with computers and an iPhone: text and photos. From a computer it always arrives on the phone by itself. From the phone it leaves with Paste in the app or with Send clipboard right in the Nexus notification: Android lets no app read the clipboard in the background, so it takes one tap.
- **Camera and microphone for a computer.** The phone captures its camera and microphone and sends them to a trusted Mac or PC. Capture runs only while Nexus is on screen, and the screen stays awake meanwhile.
- **Find device.** The phone beeps on another device's command at any time while background work is on, and rings other devices. The command goes over Bluetooth and over the network.
- **Device.** Model, system, and battery of this phone and of trusted devices nearby.

### Requirements

- A phone with Android 8 or newer.
- JDK 17 or newer.
- Android SDK: Platform 37, Build-Tools 37, NDK `28.2.13676358`, CMake `3.22.1`, and Platform-Tools. Android Studio installs them, or the command-line tools alone do: Studio is optional.
- Rust ([rustup](https://rustup.rs)) with the `aarch64-linux-android` and `x86_64-linux-android` targets.
- [Gradle 9.3.1](https://services.gradle.org/distributions/gradle-9.3.1-bin.zip). There is no `gradlew` script in the folder; the version is recorded in `gradle/wrapper/gradle-wrapper.properties`.

### Build

The build is one Gradle command from a terminal on a Mac, Windows, or Linux. The first build runs Rust itself and writes `libnexus_ffi.so` into `core/src/main/jniLibs`. The result is `nexus-android/app/Nexus.apk`.

`nexus-android/local.properties` is one line with the SDK path. The file is not committed; use forward slashes:

```text
sdk.dir=/Users/NAME/Library/Android/sdk
```

On Windows the path looks like `C:/Users/NAME/AppData/Local/Android/Sdk`.

**Mac without Android Studio.** Prepare once:

```bash
brew install openjdk@17
rustup target add aarch64-linux-android x86_64-linux-android
```

The Android command-line tools: the "Command line tools only" archive from [developer.android.com/studio](https://developer.android.com/studio#command-line-tools-only). Unpack it so the path is `~/Library/Android/sdk/cmdline-tools/latest/bin/sdkmanager`, then install the rest:

```bash
SDKM=~/Library/Android/sdk/cmdline-tools/latest/bin/sdkmanager
JAVA_HOME=/opt/homebrew/opt/openjdk@17 $SDKM --licenses
JAVA_HOME=/opt/homebrew/opt/openjdk@17 $SDKM "platform-tools" "platforms;android-37" \
  "build-tools;37.0.0" "ndk;28.2.13676358" "cmake;3.22.1"
```

Gradle: unpack `gradle-9.3.1-bin.zip` into `~/.gradle/`. Build, from `nexus-android`:

```bash
export JAVA_HOME=/opt/homebrew/opt/openjdk@17 ANDROID_HOME=$HOME/Library/Android/sdk
~/.gradle/gradle-9.3.1/bin/gradle :nexus-app:assembleDebug
```

**Windows.** PowerShell, from `nexus-android`. `JAVA_HOME` can point at the JDK inside Android Studio. Gradle's `bin` directory and `%USERPROFILE%\.cargo\bin` have to be on PATH:

```powershell
$env:JAVA_HOME = "C:\Program Files\Android\Android Studio\jbr"
$env:ANDROID_HOME = "$env:LOCALAPPDATA\Android\Sdk"
gradle :nexus-app:assembleDebug
```

**Android Studio.** File → Open, choose the `nexus-android` folder (not the whole repository), and wait for Gradle Sync. If Studio offers to create the Gradle Wrapper, accept.

### Install and run

The APK onto a connected phone (`adb` is in `platform-tools` inside the SDK):

```bash
adb install -r app/Nexus.apk
```

On the phone first: Settings → About phone, tap the build number seven times, turn on USB debugging, and allow it on the phone's screen once connected. The APK can also be copied to the phone and opened there.

From Android Studio: pick the phone at the top of the window and press Run. Emulator: Device Manager → Create Device; a Pixel with the API 35 image is enough; then Run.

### Tests

Each feature's tests live in `features/<name>/src/test`:

```bash
~/.gradle/gradle-9.3.1/bin/gradle :file-transfer:test :find-device:test :remote-camera:test :device:test
```

### First launch

Allow the camera, microphone, nearby devices, Bluetooth, and notifications. Without them there is no camera, microphone, Find device, or background work.

With background work on, tap Allow background work in Nexus Settings: Android then stops putting the Nexus network to sleep. On Xiaomi, Redmi, and POCO also tap Open app settings, turn on Autostart, and set Battery saver to No restrictions, or MIUI still closes Nexus.

### Good to know

- The sections are tabs at the bottom of the screen: Devices, Files, Clipboard, Media (camera and microphone), and Find. Settings is the gear at the top right and slides up from the bottom. The theme follows the system dark mode, and on Android 12 and newer the colours come from the wallpaper.
- The camera and the microphone work only on screen: Android does not let an app start them from the background.
- In the background Bluetooth saves the battery and looks only for Nexus devices. It still uses more battery than no background work: turn it off if every percent matters.
- With background work off, Nexus keeps the radio for five more minutes after you leave the app, then sleeps until it is opened again.
- The Mac hides Remote camera: a system camera for other apps on a Mac needs a paid Apple Developer Program membership. The phone picture shows in OBS on a Mac and as the Nexus Camera on Windows.
