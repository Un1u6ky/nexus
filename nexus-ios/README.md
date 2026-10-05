# nexus-ios

Экран-заглушка для iPhone. Сверху написано Nexus, слева меню из трёх полосок, справа шестерёнка настроек. Списки File transfer, Remote desktop, Nearby, Trusted и Log ничего не отправляют: ядро `nexus-core` сюда ещё не подключено.

This is an iPhone screen stub. The top says Nexus, the left button opens a menu, and the gear opens settings. File transfer, Remote desktop, Nearby, Trusted, and Log do not send anything. `nexus-core` is not linked here yet.

Нужны Xcode и iPhone с iOS 17 или новее. Command Line Tools, которыми собирается Mac-приложение, iPhone-сборку не делают.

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
