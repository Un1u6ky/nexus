# Безопасность / Security

[Русский](#русский) · [English](#english)

## Русский

### Как сообщить об уязвимости

Не открывайте публичный issue: так уязвимость увидят все раньше, чем выйдет исправление.

Сообщите лично через GitHub: вкладка **Security** этого репозитория → **Report a vulnerability** ([прямая ссылка](https://github.com/Un1u6ky/nexus/security/advisories/new)). Сообщение увидит только автор проекта.

Опишите, пожалуйста:

- что не так и чем это грозит;
- как это повторить: устройства, системы, версия Nexus, шаги;
- если есть — пример пакета, журнал или код, который показывает проблему.

Можно писать на русском или на английском.

### Что будет дальше

- Ответ о получении — в течение недели.
- Вместе договоримся о сроке исправления. Пока исправление не вышло, просьба не публиковать подробности.
- После выхода исправления уязвимость будет описана в [CHANGELOG.md](CHANGELOG.md) и в бюллетене безопасности GitHub. Если хотите, вас укажут как нашедшего.

### Какие версии поддерживаются

Исправления выходят только для последней версии Nexus.

### Что считается уязвимостью

От чего Nexus защищает и от чего нет, описано в [модели угроз](nexus-core/docs/security.md). Уязвимость — это, например:

- чужое устройство без подтверждения человека получает права доверенного;
- посторонний в сети или рядом по Bluetooth читает или подменяет файлы, буфер, экран, ввод, звук или данные телефона;
- пакет из сети роняет Nexus, вешает его или исполняет чужой код;
- ключ устройства или данные Nexus попадают туда, куда не должны.

Ограничения, уже названные в модели угроз, — известные, но сообщения о том, как их обойти или исправить, тоже приветствуются.

## English

### How to report a vulnerability

Do not open a public issue: that way everyone sees the vulnerability before a fix is out.

Report it privately through GitHub: the **Security** tab of this repository → **Report a vulnerability** ([direct link](https://github.com/Un1u6ky/nexus/security/advisories/new)). Only the project's author sees the report.

Please describe:

- what is wrong and what it allows;
- how to reproduce it: devices, systems, Nexus version, steps;
- if you have one, a sample packet, a log, or code that shows the problem.

You can write in English or Russian.

### What happens next

- An acknowledgement within a week.
- We agree on a time frame for the fix together. Until the fix is out, please do not publish the details.
- Once the fix is out, the vulnerability is described in [CHANGELOG.md](CHANGELOG.md) and in a GitHub security advisory. If you like, you are credited as the finder.

### Supported versions

Fixes are released only for the latest version of Nexus.

### What counts as a vulnerability

What Nexus protects against and what it does not is described in the [threat model](nexus-core/docs/security.md). A vulnerability is, for example:

- a stranger's device gets a trusted device's rights without the person confirming it;
- someone on the network or nearby over Bluetooth reads or alters files, the clipboard, the screen, input, sound, or the phone's data;
- a packet from the network crashes Nexus, hangs it, or runs someone else's code;
- the device key or Nexus data ends up where it should not.

Limitations already named in the threat model are known, but reports on how to get around them or fix them are welcome too.
