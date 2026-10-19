# nexus-ios

Приложение для iPhone. Ядро `nexus-core` подключено. В меню File transfer, Clipboard sync, Remote camera и Remote audio. В системном «Поделиться» Nexus принимает файл и спрашивает, на какой компьютер его отправить. Удалённого стола и общего курсора на iPhone нет. Буфер уходит кнопкой Paste: в фоне iOS останавливает приложение, поэтому само оно копирование не видит. Камера и микрофон работают, только пока Nexus на экране, и уход из приложения их останавливает. Пока идёт захват, экран не гаснет. Кадры и звук уходят на доверенный Mac по второму TLS-соединению. На Mac звук не играет в колонки: там шкала уровня и системный вход Nexus Microphone. Пункт Remote camera в меню Mac скрыт, потому что системная камера для других программ требует платный Apple Developer Program.

This is the iPhone app. `nexus-core` is linked. The menu has File transfer, Clipboard sync, Remote camera, and Remote audio. The system share sheet can hand a file to Nexus, which asks which computer should receive it. Remote desktop and the shared pointer are not on iPhone. Clipboard leaves with the Paste button, because iOS stops the app in the background and it cannot watch copies there. The camera and microphone run only while Nexus is on screen, and leaving the app stops them. While either capture is running, the screen stays awake. Frames and audio go to a trusted Mac on a second TLS connection. The Mac does not play that audio through its speakers: it shows a level meter and writes the Nexus Microphone input. The Mac menu hides Remote camera, because a system camera for other apps needs a paid Apple Developer Program membership.

Нужны Xcode и iPhone с iOS 17 или новее. Command Line Tools, которыми собирается Mac-приложение, iPhone-сборку не делают. Перед первой сборкой Xcode сам собирает библиотеку ядра.

## Поставить на свой iPhone

1. Установи Xcode из App Store и один раз открой его, чтобы докачались компоненты.
2. Открой `nexus-ios/Nexus.xcodeproj`.
3. Подключи iPhone кабелем. На телефоне нажми «Доверять».
4. Вверху Xcode вместо симулятора выбери свой iPhone.
5. Выбери цель Nexus, вкладка Signing & Capabilities. Включи Automatically manage signing и выбери свою Apple ID в Team. Bundle id уже `local.nexus.ios`; если Xcode скажет, что он занят, допиши к нему что-нибудь своё, например `local.nexus.ios.123`.
6. Нажми Run. Приложение установится на телефон. Если iPhone пишет, что разработчик не доверенный: Настройки → Основные → VPN и управление устройством → доверить своему Apple ID.

Бесплатный Apple ID держит такую установку около 7 дней, потом Run надо нажать снова. Отдельный IPA для этого не нужен.

## IPA

IPA нужен, чтобы поставить сборку без кнопки Run. В Xcode: Product → Archive, затем Distribute App → Debugging или Release Testing. Для установки на телефон, который не подключён к этому Xcode, нужен платный аккаунт Apple Developer. TestFlight идёт тем же путём: Archive → App Store Connect.