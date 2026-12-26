"""Russian for the Android app, on top of ru.py. Keys are the English text as Kotlin builds it, with %@ for a
text value and %lld for a number. A key here overrides the same key in ru.py (for example the phone wording
in place of the iPhone's). localize.py writes nexus-android/core/src/main/assets/ru.json from both tables."""

RU_ANDROID = {
    # Nexus Direct
    "Connect to %@": "Подключиться к %@",
    "Waiting for Windows. Keep Nexus open on both devices.": "Ожидаем ПК с Windows. Оставьте Nexus открытым на обоих устройствах.",
    "Confirm the Wi-Fi connection.": "Подтвердите подключение к Wi-Fi.",
    "Confirm the Wi-Fi connection on the other device.": "Подтвердите подключение к Wi-Fi на другом устройстве.",
    "Nexus Direct connected": "Подключено через Nexus Direct",
    "Allow nearby Wi-Fi or location access for Nexus Direct.": "Разрешите Nexus Direct доступ к устройствам поблизости или геопозиции.",

    # Tabs, pages, and common words
    "Trackpad is unavailable on this computer.": "Сенсорная панель недоступна на этом компьютере.",
    "This device could not decode the shared screen.": "Не удалось настроить декодер экрана на этом устройстве.",
    "Waiting for picture…": "Ожидаем изображение…",
    "Back": "Назад",
    "Private clipboard content is not shared.": "Конфиденциальное содержимое буфера не передаётся.",
    "More": "Ещё",
    "Dismiss": "Скрыть",
    "Background": "Фоновая работа",
    "Sound": "Звук",
    "Photo": "Фото",
    "This phone": "Этот телефон",
    "Pairing": "Создание пары",
    "Use screen lock": "Использовать код блокировки",
    "Pair with %@": "Пара с %@",
    "Waiting for %@ to allow, code %@": "Жду разрешения от %@, код %@",
    "Accept asks for this phone's fingerprint, face, or passcode.": "«Принять» попросит отпечаток пальца, лицо или код этого телефона.",
    "%@ wants to send %@.": "%@ хочет отправить %@.",
    "%@ left": "%@ больше не видно", "%@ is confirmed": "%@ подтверждено", "Incoming file from %@": "Входящий файл от %@",
    "Transfer cancelled": "Передача отменена", "A message did not reach %@": "Сообщение не дошло до %@",

    # Devices and files
    "Confirm a device on the Devices tab first.": "Сначала подтвердите устройство на вкладке «Устройства».",
    "No computer yet": "Компьютеров пока нет",
    "Choose a computer first.": "Сначала выберите компьютер.",
    "Send files": "Отправить файлы",
    "Send photos": "Отправить фото",
    "Transferring": "Передаётся",
    "Failed": "Не удалось",
    "Transfer completed": "Передача завершена",
    "Show in folder": "Показать в папке",
    "That computer cannot receive files.": "Этот компьютер не принимает файлы.",
    "That file could not be read.": "Не удалось прочитать файл.",
    "Downloads/Nexus": "Загрузки/Nexus",
    "Internal storage/%@": "Внутренняя память/%@",
    "Saved to %@": "Сохранено в %@",
    "Saved to Downloads/Nexus": "Сохранено в Загрузки/Nexus",
    "Downloads did not accept the file": "Загрузки не приняли файл",
    "The file was received, but it could not be saved to %@.": "Файл получен, но сохранить его в %@ не удалось.",
    "The photo was received, but it could not be saved to Downloads/Nexus.": "Фото получено, но сохранить его в Загрузки/Nexus не удалось.",
    "No app can open this link.": "Нет приложения, которое может открыть эту ссылку.",
    "No app here can open it. It is in %@.": "На телефоне нет приложения, которое это откроет. Файл лежит в %@.",
    "Nexus could not read this phone.": "Nexus не смог прочитать данные этого телефона.",
    "The Nexus core library is missing. Install Rust and the Android NDK, then rebuild.": "Нет библиотеки ядра Nexus. Установите Rust и Android NDK и соберите приложение заново.",

    # Clipboard
    "Clipboard sent": "Буфер отправлен",
    "Clipboard sync is off.": "Синхронизация буфера выключена.",
    "Android does not read the clipboard in the background. Tap Paste, or Send clipboard in the Nexus notification, to send what you copied to %@.":
        "Android не читает буфер в фоне. Нажмите «Вставить» или «Отправить буфер» в уведомлении Nexus, чтобы отправить скопированное на %@.",

    # Links
    "A Mac, a Windows PC, or a Linux computer with Nexus open shows here.": "Здесь появится Mac, компьютер с Windows или Linux, на котором открыт Nexus.",
    "A link opens in the computer's browser. Other text lands on its clipboard. Share text or a link to Nexus from any app to do the same.":
        "Ссылка откроется в браузере компьютера, другой текст попадёт в его буфер. То же можно сделать из любого приложения через «Поделиться» → Nexus.",
    "From %@ · %@": "От %@ · %@",
    "To %@ · %@": "На %@ · %@",
    "Link from %@": "Ссылка с %@",
    "Text from %@ is on the clipboard.": "Текст с %@ в буфере обмена.",
    "Call from %@": "Звонок с %@",
    "Message from %@": "Сообщение с %@",
    "From computers": "С компьютеров",
    "Tap to open": "Нажмите, чтобы открыть",

    # Remote
    "A computer with Nexus open shows here. Turn on Remote control on the computer first.": "Здесь появится компьютер, на котором открыт Nexus. Сначала включите на нём «Пульт».",
    "%lld %": "%lld %",
    "%@ · muted": "%@ · без звука",
    "Power": "Питание",

    # Media
    "From a computer": "С компьютера",
    "A Mac, a Windows PC, or a Linux computer turns these on.": "Их включает Mac, компьютер с Windows или Linux.",
    "A computer starts this from its Sound on phone page.": "Компьютер включает это на странице «Звук на телефоне».",
    "Phone sound on a computer": "Звук телефона на компьютере",
    "Needs Android 10 or newer.": "Нужен Android 10 или новее.",
    "Sending to %@.": "Передаётся на %@.",
    "Music and video apps play on the computer. Calls and apps that block it stay on the phone.": "Музыка и видео заиграют на компьютере. Звонки и приложения, которые это запрещают, останутся на телефоне.",

    # Find
    "Play a sound on a trusted device that is nearby. This phone does not search for itself.": "Включите звук на доверенном устройстве рядом. Этот телефон сам себя не ищет.",
    "This phone is playing a sound.": "Этот телефон играет звук.",
    "Bluetooth is off": "Bluetooth выключен",
    "No Bluetooth permission": "Нет разрешения на Bluetooth",
    "Bluetooth scan did not start": "Поиск по Bluetooth не запустился",
    "Bluetooth scan failed (%@)": "Поиск по Bluetooth не удался (%@)",
    "Bluetooth scan failed: %@": "Поиск по Bluetooth не удался: %@",
    "Bluetooth advertise did not start": "Объявление по Bluetooth не запустилось",
    "Bluetooth advertise failed (%@)": "Объявление по Bluetooth не удалось (%@)",
    "Bluetooth advertise failed: %@": "Объявление по Bluetooth не удалось: %@",

    # Device info
    "Model, system, and battery of this phone and of paired devices nearby.": "Модель, система и батарея этого телефона и подключённых устройств рядом.",
    "Battery unknown": "Заряд неизвестен",
    "%lld% · charging": "%lld% · заряжается",
    "%lld% · full": "%lld% · заряжен",

    # Settings
    "Share from this phone": "Доступ с этого телефона",
    "Computers can browse and copy photos and videos.": "Компьютеры смогут смотреть и копировать фото и видео.",
    "Computers can read names, numbers, and email addresses.": "Компьютеры смогут читать имена, номера и адреса почты.",
    "Computers can read events for the next weeks.": "Компьютеры смогут читать события на ближайшие недели.",
    "Notifications from this phone show on trusted computers.": "Уведомления этого телефона появятся на доверенных компьютерах.",
    "Allow notification access for Nexus in Android settings.": "Разрешите Nexus доступ к уведомлениям в настройках Android.",
    "Open notification access": "Открыть доступ к уведомлениям",
    "Sharing works while Nexus runs. Computers ask only while you allow it here.": "Доступ работает, пока запущен Nexus. Компьютеры получают данные, только пока это разрешено здесь.",
    "Keep running in the background": "Работать в фоне",
    "Files, the clipboard from computers, and Find device keep working off screen. A notification stays in the shade, with Send clipboard.":
        "Файлы, буфер с компьютеров и поиск устройства работают и без экрана. В шторке остаётся уведомление с кнопкой «Отправить буфер».",
    "Off screen, Nexus stops five minutes after you leave it.": "Без экрана Nexus останавливается через пять минут после выхода.",
    "Allow background work": "Разрешить фоновую работу",
    "On Xiaomi, Redmi, and POCO also turn on Autostart and set Battery saver to No restrictions for Nexus.": "На Xiaomi, Redmi и POCO ещё включите для Nexus автозапуск и выберите «Нет ограничений» в экономии батареи.",
    "Open app settings": "Открыть настройки приложения",

    # Notification in the shade
    "Nexus is running in the background": "Nexus работает в фоне",
    "Nexus is using the camera": "Nexus использует камеру",
    "Nexus is sending this phone's sound": "Nexus передаёт звук этого телефона",
    "Nexus is playing a computer's sound": "Nexus играет звук компьютера",
    "Send clipboard": "Отправить буфер",
    "A computer": "Компьютер",

    # Inbox, kept as the history of one device
    "Touch and hold a device for its history (what it sent to this phone), or to remove or block it.": "Нажмите и удерживайте устройство, чтобы открыть его историю (то, что оно прислало на этот телефон), убрать его или заблокировать.",
    "%@ · %@": "%@ · %@",
    "Nothing here yet.": "Здесь пока пусто.",
    "A computer can send a number to call or a message to write. While Nexus is on screen it opens at once; otherwise it waits here. Links are under Share › Links.":
        "Компьютер может прислать номер для звонка или сообщение. Пока Nexus на экране, это открывается сразу, а иначе ждёт здесь. Ссылки — в разделе Обмен › Ссылки.",
    "A number opens in the dialer and a message in Messages: you place the call and send the message yourself.":
        "Номер открывается в наборе номера, а сообщение — в «Сообщениях»: позвонить и отправить нужно самому.",
    "Link": "Ссылка",
    "Copied.": "Скопировано.",
    "The photo could not be received.": "Не удалось принять фото.",
    "Text": "Текст",
    "%@ from %@ · %@": "%@ с %@ · %@",

    # Phone sound on a computer
    "Mute this phone while sending": "Глушить телефон во время передачи",
    "The volume goes to zero while the sound plays on the computer and comes back afterwards.":
        "Пока звук играет на компьютере, громкость телефона на нуле, потом она возвращается.",
    "The clipboard holds a file. Send files from Files.": "В буфере обмена файл. Файлы отправляются из раздела «Файлы».",
    # Quiet mode
    "Quiet mode": "Не беспокоить",
    "Do Not Disturb with computers": "«Не беспокоить» вместе с компьютерами",
    "Do Not Disturb turns on and off together on this phone and on a trusted Linux computer.": "«Не беспокоить» включается и выключается вместе на этом телефоне и на доверенном компьютере с Linux.",
    "Allow Do Not Disturb access for Nexus in Android settings.": "Разрешите Nexus доступ к режиму «Не беспокоить» в настройках Android.",
    "Open Do Not Disturb access": "Открыть доступ к «Не беспокоить»",
    "No mail app on this phone. Copy the address instead.": "На телефоне нет почтового приложения. Скопируйте адрес.",
    "Nexus sends only files that other apps share with it.": "Nexus отправляет только файлы, которыми с ним поделилось другое приложение.",
    "Nexus is using the microphone": "Nexus использует микрофон",
    "Access for this phone": "Доступ для этого телефона",
    "%@ → %@ · %@": "%@ → %@ · %@",
    "%@ · %@ · %@": "%@ · %@ · %@",
    "Accepted %@ from %@": "Принят %@ от %@",
    "Declined %@ from %@": "Отклонён %@ от %@",
    "Allowed %@ to pair": "Разрешено подключение %@",
    "Declined pairing with %@": "Отклонено подключение %@",
    "Pairing failed: %@": "Подключение не удалось: %@",
    "Removed %@": "Убрано: %@",
    "Blocked %@": "Заблокировано: %@",
    "Clipboard from %@": "Буфер от %@",
    "Find device signal": "Сигнал «Найти устройство»",
    "Sending %@ failed: %@": "Не удалось отправить %@: %@",
    "Sending %lld item(s) to %@": "Отправка на %@, объектов: %lld",
    "Sending %lld item(s) to %@, not confirmed": "Отправка на неподтверждённое %@, объектов: %lld",
    "Transfer completed: %@": "Передача завершена: %@",
    "Transfer cancelled: %@": "Передача отменена: %@",
    "A computer asked for the camera and the microphone": "Компьютер запросил камеру и микрофон",
    "A computer asked for the camera": "Компьютер запросил камеру",
    "A computer asked for the microphone": "Компьютер запросил микрофон",
    "a device": "устройство",
    "file": "файл",
    "Allow %@ to pair with this phone.": "Разрешить %@ подключиться к этому телефону.",

    # The phone as a second display of a computer (Media tab)
    # Settings › About › Update.
    "Android did not install the update.": "Android не установил обновление.",
    "Allow Nexus to install apps, then press Update again.": "Разрешите Nexus устанавливать приложения и снова нажмите «Обновить».",
    # Calls and messages, call history, SMS and phone headset.
    "Calls & messages": "Звонки и сообщения",
    "Call history": "Журнал звонков",
    "Messages": "Сообщения",
    "Calls and messages go only to trusted computers that are allowed for this phone.": "Звонки и сообщения уходят только доверенным компьютерам, которым это разрешено для этого телефона.",
    "Answer, decline, and end calls from trusted computers.": "Отвечать на звонки, отклонять и завершать их с доверенных компьютеров.",
    "Show this phone's call log on trusted computers.": "Показывать журнал звонков этого телефона на доверенных компьютерах.",
    "Read and send SMS from trusted computers.": "Читать и отправлять SMS с доверенных компьютеров.",
    "Calls in apps need notification access.": "Для звонков в приложениях нужен доступ к уведомлениям.",
    "Allow Phone permissions for calls in Android settings.": "Разрешите Nexus доступ к телефону в настройках Android.",
    "Allow call log permission in Android settings.": "Разрешите Nexus доступ к журналу звонков в настройках Android.",
    "Allow SMS permissions for messages in Android settings.": "Разрешите Nexus доступ к SMS в настройках Android.",
    "Nexus does not mark SMS as read or delete them. SMS sent through Nexus may not appear in the messaging app.": "Nexus не отмечает SMS прочитанными и не удаляет их. Отправленные через Nexus SMS могут не появиться в приложении сообщений.",
}
