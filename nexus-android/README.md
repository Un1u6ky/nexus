# nexus-android

Экран-заглушка для Android. Сверху написано Nexus, слева меню из трёх полосок, справа шестерёнка настроек. Списки File transfer, Remote desktop, Nearby, Trusted и Log ничего не отправляют: ядро `nexus-core` сюда ещё не подключено.

This is an Android screen stub. The top says Nexus, the left button opens a menu, and the gear opens settings. File transfer, Remote desktop, Nearby, Trusted, and Log do not send anything. `nexus-core` is not linked here yet.

Нужны Android Studio и эмулятор или телефон с Android 8 или новее.

## Запуск в эмуляторе

1. Установи [Android Studio](https://developer.android.com/studio) и один раз открой её, чтобы докачались Android SDK и образ системы.
2. File → Open и выбери папку `nexus-android` (не весь репозиторий `nexus`). Дождись Gradle Sync. Если Studio спросит, создать ли Gradle Wrapper, согласись.
3. Device Manager → Create Device. Для проверки хватит Pixel с образом API 35 (Android 15). Нажми загрузку образа, если его ещё нет, затем Finish.
4. Запусти эмулятор кнопкой Play в Device Manager и дождись рабочего стола.
5. Вверху окна проекта в списке устройств выбери этот эмулятор и нажми Run. На экране эмулятора откроется Nexus.
6. Три полоски слева открывают список. Нажатие на File transfer или Remote desktop меняет текст на главном экране. Шестерёнка открывает пустые настройки.

На телефон: включи режим разработчика и отладку по USB, подключи кабель, разреши отладку и выбери телефон вместо эмулятора перед Run.
