# nexus-ios

Приложение для iPhone. Ядро `nexus-core` подключено. В меню только File transfer и Clipboard sync. Удалённый стол и общий курсор на iPhone нет. Буфер уходит кнопкой Paste: в фоне iOS останавливает приложение, поэтому само оно копирование не видит.

This is the iPhone app. `nexus-core` is linked. The menu has File transfer and Clipboard sync only. Remote desktop and the shared pointer are not on iPhone. Clipboard leaves with the Paste button, because iOS stops the app in the background and it cannot watch copies there.

Нужны Xcode и iPhone с iOS 17 или новее. Command Line Tools, которыми собирается Mac-приложение, iPhone-сборку не делают. Перед первой сборкой Xcode сам собирает библиотеку ядра.

## Поставить на свой iPhone

1. Установи Xcode из App Store и один раз открой его, чтобы докачались компоненты.
2. Открой `nexus-ios/Nexus.xcodeproj`.
3. Подключи iPhone кабелем. На телефоне нажми «Доверять».
4. Вверху Xcode вместо симулятора выбери свой iPhone.
5. Выбери цель Nexus, вкладка Signing & Capabilities. Включи Automatically manage signing и выбери свою Apple ID в Team. Bundle id уже `local.nexus.ios`; если Xcode скажет, что он занят, допиши к нему что-нибудь своё, например `local.nexus.ios.daniil`.
6. Нажми Run. Приложение установится на телефон. Если iPhone пишет, что разработчик не доверенный: Настройки → Основные → VPN и управление устройством → доверить своему Apple ID.

Бесплатный Apple ID держит такую установку около 7 дней, потом Run надо нажать снова. Отдельный IPA для этого не нужен.

## IPA

IPA нужен, чтобы поставить сборку без кнопки Run. В Xcode: Product → Archive, затем Distribute App → Debugging или Release Testing. Для установки на телефон, который не подключён к этому Xcode, нужен платный аккаунт Apple Developer. TestFlight идёт тем же путём: Archive → App Store Connect.
