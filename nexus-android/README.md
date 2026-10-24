# nexus-android

Приложение для Android. Ядро `nexus-core` подключено. В меню File transfer, Clipboard sync, Remote camera, Remote audio, Find device и Device. Новое сопряжение подтверждается отпечатком, лицом или паролем экрана блокировки. Отмена оставляет запрос. Входящий файл это подтверждение не требует. В системном «Поделиться» Nexus принимает файл и спрашивает, на какой компьютер его отправить. Удалённого стола и общего курсора на телефоне нет. Буфер уходит кнопкой Paste: Android не даёт читать буфер в фоне. Камера и микрофон работают, только пока Nexus на экране, и уход из приложения их останавливает. Пока идёт захват, экран не гаснет. Кадры и звук уходят на доверенный компьютер по второму TLS-соединению. На Mac звук не играет в колонки: там шкала уровня и системный вход Nexus Microphone. Пункт Remote camera в меню Mac скрыт, потому что системная камера для других программ требует платный Apple Developer Program.

This is the Android phone app. `nexus-core` is linked. The menu has File transfer, Clipboard sync, Remote camera, Remote audio, Find device, and Device. A new pairing is confirmed with a fingerprint, face, or the lock-screen passcode. Cancelling leaves the request on screen. An incoming file does not ask for that confirmation. The system share sheet can hand a file to Nexus, which asks which computer should receive it. Remote desktop and the shared pointer are not on the phone. Clipboard leaves with the Paste button, because Android does not let an app read the clipboard in the background. The camera and microphone run only while Nexus is on screen, and leaving the app stops them. While either capture is running, the screen stays awake. Frames and audio go to a trusted computer on a second TLS connection. The Mac does not play that audio through its speakers: it shows a level meter and writes the Nexus Microphone input. The Mac menu hides Remote camera, because a system camera for other apps needs a paid Apple Developer Program membership.

Сборка кладёт APK в `nexus-android/app`. Исходники окна — в `nexus-app`, вызовы ядра — в `core`, экраны — в `features`.

The build writes the APK to `nexus-android/app`. The window sources live in `nexus-app`, the core calls live in `core`, and the screens live in `features`.

Нужны Android Studio, Rust и NDK. Телефон — Android 8 или новее. Без Rust и NDK библиотека ядра не соберётся.

## Поставить на свой телефон

1. Установи [Android Studio](https://developer.android.com/studio). В SDK Manager поставь Android SDK, Android SDK Platform 37 и NDK (Side by side).
2. Установи [Rust](https://rustup.rs). В терминале выполни `rustup target add aarch64-linux-android x86_64-linux-android`. Каталог `%USERPROFILE%\.cargo\bin` должен быть в PATH, иначе Gradle не найдёт `cargo`.
3. File → Open и выбери папку `nexus-android` (не весь репозиторий `nexus`). Дождись Gradle Sync. Если Studio спросит, создать ли Gradle Wrapper, согласись.
4. На телефоне открой Настройки → О телефоне и нажми номер сборки семь раз. Включи параметры разработчика и отладку по USB.
5. Подключи телефон кабелем и разреши отладку на его экране.
6. Вверху окна проекта выбери этот телефон и нажми Run. Приложение установится на телефон. Готовый файл — `nexus-android/app/Nexus.apk`.
7. При первом запуске разреши камеру, микрофон, устройства поблизости и Bluetooth.

## Собрать APK на компьютере

Кнопка Run для этого не нужна. Нужны JDK 17 или новее, Android SDK Platform 37, NDK (Side by side), Rust с целями `aarch64-linux-android` и `x86_64-linux-android`, и [Gradle 9.3.1](https://services.gradle.org/distributions/gradle-9.3.1-bin.zip). Скрипта `gradlew` в каталоге нет: эта версия Gradle записана в `gradle/wrapper/gradle-wrapper.properties`. Каталог `bin` Gradle и `%USERPROFILE%\.cargo\bin` должны быть в PATH.

В `nexus-android/local.properties` одна строка. Этот файл не коммитится. Слэши прямые:

```text
sdk.dir=C:/Users/NAME/AppData/Local/Android/Sdk
```

PowerShell из `nexus-android`. `JAVA_HOME` может указывать на JDK внутри Android Studio:

```powershell
$env:JAVA_HOME = "C:\Program Files\Android\Android Studio\jbr"
$env:ANDROID_HOME = "$env:LOCALAPPDATA\Android\Sdk"
gradle :nexus-app:assembleDebug
```

Первая сборка сама вызывает Rust и кладёт `libnexus_ffi.so` в `core/src/main/jniLibs`. Готовый файл — `nexus-android/app/Nexus.apk`. Поставить его на подключённый телефон (`adb` лежит в `%LOCALAPPDATA%\Android\Sdk\platform-tools`):

```powershell
adb install -r app\Nexus.apk
```

## Запуск в эмуляторе

1. Device Manager → Create Device. Для проверки хватит Pixel с образом API 35 (Android 15). Нажми загрузку образа, если его ещё нет, затем Finish.
2. Запусти эмулятор кнопкой Play в Device Manager и дождись рабочего стола.
3. Вверху окна проекта выбери этот эмулятор и нажми Run.

Android Studio, Rust, and the NDK are required. The phone needs Android 8 or newer. Without Rust and the NDK the core library does not build.

## Install on a phone

1. Install [Android Studio](https://developer.android.com/studio). In the SDK Manager install the Android SDK, Android SDK Platform 37, and NDK (Side by side).
2. Install [Rust](https://rustup.rs). In a terminal run `rustup target add aarch64-linux-android x86_64-linux-android`. `%USERPROFILE%\.cargo\bin` has to be on PATH, or Gradle will not find `cargo`.
3. File → Open and choose the `nexus-android` folder (not the whole `nexus` repository). Wait for Gradle Sync. If Studio asks to create the Gradle Wrapper, accept.
4. On the phone open Settings → About phone and tap the build number seven times. Turn on developer options and USB debugging.
5. Connect the phone with a cable and allow debugging on its screen.
6. At the top of the project window select that phone and press Run. The app installs on the phone. The built file is `nexus-android/app/Nexus.apk`.
7. On first launch allow the camera, microphone, nearby devices, and Bluetooth.

## Build the APK on a PC

Run is not required. You need JDK 17 or newer, Android SDK Platform 37, NDK (Side by side), Rust with the `aarch64-linux-android` and `x86_64-linux-android` targets, and [Gradle 9.3.1](https://services.gradle.org/distributions/gradle-9.3.1-bin.zip). There is no `gradlew` script in the folder: that Gradle version is recorded in `gradle/wrapper/gradle-wrapper.properties`. Gradle's `bin` directory and `%USERPROFILE%\.cargo\bin` have to be on PATH.

`nexus-android/local.properties` is one line. That file is not committed. Use forward slashes:

```text
sdk.dir=C:/Users/NAME/AppData/Local/Android/Sdk
```

PowerShell, from `nexus-android`. `JAVA_HOME` can point at the JDK inside Android Studio:

```powershell
$env:JAVA_HOME = "C:\Program Files\Android\Android Studio\jbr"
$env:ANDROID_HOME = "$env:LOCALAPPDATA\Android\Sdk"
gradle :nexus-app:assembleDebug
```

The first build runs Rust itself and writes `libnexus_ffi.so` into `core/src/main/jniLibs`. The APK is `nexus-android/app/Nexus.apk`. Install it on a connected phone (`adb` is in `%LOCALAPPDATA%\Android\Sdk\platform-tools`):

```powershell
adb install -r app\Nexus.apk
```

## Run in the emulator

1. Device Manager → Create Device. A Pixel with the API 35 image (Android 15) is enough. Download the image if it is not there, then Finish.
2. Start the emulator with Play in Device Manager and wait for the home screen.
3. At the top of the project window select that emulator and press Run.
